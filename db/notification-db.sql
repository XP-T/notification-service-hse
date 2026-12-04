-- notification-db: PostgreSQL 16. Схема уведомлений и заданий на отправку.

CREATE TABLE notifications (
    id uuid PRIMARY KEY,
    sender_id text NOT NULL,
    idempotency_key uuid NOT NULL,
    request_hash bytea NOT NULL,
    recipient_id text NOT NULL,
    channel text NOT NULL CHECK (channel IN ('push', 'sms', 'email')),
    destination text,
    body text,
    status text NOT NULL DEFAULT 'accepted'
        CHECK (status IN ('accepted', 'retrying', 'accepted_by_provider', 'failed')),
    received_at timestamptz NOT NULL,
    created_at timestamptz NOT NULL DEFAULT now(),
    provider_accepted_at timestamptz,
    provider_message_id text,
    last_error text,
    UNIQUE (sender_id, idempotency_key)
);

CREATE INDEX notifications_created_at_idx ON notifications (created_at);

-- Одна строка в этой таблице представляет задание на отправку.
-- Она создаётся атомарно с notifications и удаляется после конечного статуса.
CREATE TABLE delivery_jobs (
    notification_id uuid PRIMARY KEY REFERENCES notifications(id) ON DELETE CASCADE,
    state text NOT NULL DEFAULT 'pending' CHECK (state IN ('pending', 'leased')),
    available_at timestamptz NOT NULL DEFAULT now(),
    lease_until timestamptz,
    lease_token uuid,
    attempt_count integer NOT NULL DEFAULT 0,
    created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX delivery_jobs_ready_idx
    ON delivery_jobs (state, available_at, lease_until);

-- Q1 createNotification [S1,S2,S3], notification-api -> notification-db.
-- Одно атомарное SQL-выражение; при конфликте отдельный SELECT.
-- $1=id, $2=sender_id, $3=key, $4=hash, $5=recipient_id,
-- $6=channel, $7=destination, $8=body, $9=received_at от gateway.
-- request_hash считается в API по каноническим recipient_id, channel,
-- destination и body, чтобы тот же ключ с другими данными дал 409.
WITH created AS (
    INSERT INTO notifications
        (id, sender_id, idempotency_key, request_hash, recipient_id,
         channel, destination, body, received_at)
    VALUES ($1, $2, $3, $4, $5, $6, $7, $8, $9)
    ON CONFLICT (sender_id, idempotency_key) DO NOTHING
    RETURNING id, status, created_at
), queued AS (
    INSERT INTO delivery_jobs (notification_id)
    SELECT id FROM created
    RETURNING notification_id
)
SELECT c.id, c.status, c.created_at
FROM created c JOIN queued q ON q.notification_id = c.id;
-- Если created пуст, отдельным чтением:
SELECT id, request_hash, status, created_at, provider_accepted_at, last_error
FROM notifications
WHERE sender_id = $2 AND idempotency_key = $3;
-- notification-api сравнивает hash: равен -> 202 с прежним ID, иной -> 409.

-- Q2 getNotification [S4], notification-api -> notification-db.
-- $1=id, $2=sender_id. Оператор передаёт sender_id явно и проходит ACL в API.
SELECT id, status, created_at, provider_accepted_at, last_error
FROM notifications WHERE id = $1 AND sender_id = $2;

-- Q3 claimDeliveryJobs [S1,S2,S3], delivery-worker -> notification-db.
-- Один вызов забирает до 100 готовых заданий. Лизинг защищает от двух воркеров.
WITH picked AS (
    SELECT notification_id FROM delivery_jobs
    WHERE available_at <= now()
      AND (state = 'pending' OR (state = 'leased' AND lease_until < now()))
    ORDER BY available_at
    FOR UPDATE SKIP LOCKED
    LIMIT 100
), claimed AS (
    UPDATE delivery_jobs j
    SET state = 'leased', lease_until = now() + interval '20 seconds',
        lease_token = gen_random_uuid(), attempt_count = attempt_count + 1
    FROM picked p
    WHERE j.notification_id = p.notification_id
    RETURNING j.notification_id, j.lease_token, j.attempt_count
)
SELECT c.notification_id, c.lease_token, c.attempt_count,
       n.channel, n.destination, n.body, n.received_at, n.created_at
FROM claimed c JOIN notifications n ON n.id = c.notification_id;

-- Q4 markProviderAccepted [S1,S2,S3], delivery-worker -> notification-db.
-- $1=notification_id, $2=lease_token, $3=provider_message_id.
-- Применять только при совпадении действующей аренды.
BEGIN;
SELECT notification_id FROM delivery_jobs
WHERE notification_id = $1 AND lease_token = $2 FOR UPDATE;
UPDATE notifications
SET status = 'accepted_by_provider', provider_accepted_at = now(),
    provider_message_id = $3, last_error = NULL
WHERE id = $1 AND status IN ('accepted', 'retrying')
  AND EXISTS (SELECT 1 FROM delivery_jobs
              WHERE notification_id = $1 AND lease_token = $2);
DELETE FROM delivery_jobs WHERE notification_id = $1 AND lease_token = $2;
COMMIT;

-- Q5 scheduleRetry [S1,S2,S3], delivery-worker -> notification-db.
-- $1=notification_id, $2=lease_token, $3=error_code, $4=next_attempt_at.
BEGIN;
SELECT notification_id FROM delivery_jobs
WHERE notification_id = $1 AND lease_token = $2 FOR UPDATE;
UPDATE notifications SET status = 'retrying', last_error = $3
WHERE id = $1 AND status IN ('accepted', 'retrying')
  AND EXISTS (SELECT 1 FROM delivery_jobs
              WHERE notification_id = $1 AND lease_token = $2);
UPDATE delivery_jobs
SET state = 'pending', available_at = $4, lease_until = NULL,
    lease_token = NULL
WHERE notification_id = $1 AND lease_token = $2;
COMMIT;

-- Q6 markFailed [S1,S2,S3], delivery-worker -> notification-db.
-- $1=notification_id, $2=lease_token, $3=error_code.
BEGIN;
SELECT notification_id FROM delivery_jobs
WHERE notification_id = $1 AND lease_token = $2 FOR UPDATE;
UPDATE notifications SET status = 'failed', last_error = $3
WHERE id = $1 AND status IN ('accepted', 'retrying')
  AND EXISTS (SELECT 1 FROM delivery_jobs
              WHERE notification_id = $1 AND lease_token = $2);
DELETE FROM delivery_jobs WHERE notification_id = $1 AND lease_token = $2;
COMMIT;

-- Q7 retentionContent [all], ежедневная внутренняя операция БД.
UPDATE notifications SET destination = NULL, body = NULL
WHERE created_at < now() - interval '30 days'
  AND (destination IS NOT NULL OR body IS NOT NULL);

-- Q8 retentionMetadata [all], ежедневная внутренняя операция БД.
DELETE FROM notifications
WHERE created_at < now() - interval '90 days';
