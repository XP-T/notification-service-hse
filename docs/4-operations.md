# Управление трафиком, доставка и метрики

Конфигурация продолжает [ДЗ №3](3-platform.md): Istio и Prometheus работают в dev и prod. Сценарий для SLI: чтение статуса уведомления, `GET /v1/notifications/{notificationId}` (S4 из [ДЗ №2](2-architecture.md#slo-и-бюджеты-ошибок)). Канареечного трафика в этом задании нет.

## MAPPING: маршруты и повторы

| Связь | Операция и идемпотентность | Бюджет из ДЗ №2 | VirtualService и маршрут | timeout | retries |
| --- | --- | --- | --- | --- | --- |
| 2a | `createNotification`, повтор безопасен с тем же `Idempotency-Key` | 500 мс, 1 попытка, паузы нет | `notifications`, `create-post` | 500ms | `attempts: 0` |
| 2b | `getNotification`, чтение | 300 мс, 1 попытка, паузы нет | `notifications`, `status-get` | 300ms | `attempts: 0` |

Это все синхронные HTTP-вызовы через mesh из [CONTRACTS](2-architecture.md#contracts). Входящий `POST` сопоставляется по методу и точному пути, `GET` по методу и шаблону `/v1/notifications/{id}`. При `attempts: 0` параметры `perTryTimeout`, `retryOn` и `backoff` не задаются. Istio не повторяет запросы, поэтому клиентские повторы по ДЗ №2 не дублируются. Вне mesh отправитель повторяет `POST` после `429/503` с прежним ключом; API и воркер задают таймауты и повторы SQL в своём клиенте; воркер повторно обращается к внешнему агрегатору только через новое задание очереди. Для связи 5 таймауты push/SMS/email составляют 1,5/8/12 с.

## POOL: notification-api

| Поле DestinationRule | Значение | Влияние |
| --- | --- | --- |
| `trafficPolicy.loadBalancer.simple` | `LEAST_REQUEST` | Новые запросы идут к менее занятым репликам. |
| `trafficPolicy.connectionPool.tcp.maxConnections` | 2000 | Ограничивает число одновременных соединений к API на клиентском proxy. |
| `trafficPolicy.outlierDetection` | 5 ошибок 5xx, проверка каждые 10 с, исключение на 30 с, максимум 50% реплик | Сбойная реплика временно убирается из балансировки; не исключается сразу весь пул. |

`PeerAuthentication` требует `STRICT` для API и воркера. На порту приложения `9090` mTLS выключен только для сбора метрик. Шлюз принимает внешний HTTPS с клиентским сертификатом, а к API обращается через Istio mTLS. Обычный трафик на `8080` остаётся зашифрованным.

## Доставка через Argo CD

Манифесты находятся в `deploy/argocd/`. Два `AppProject` ограничивают репозиторий, кластеры, пространства имён и виды ресурсов: приложения разворачиваются только в `notifications`, мониторинг в `monitoring`, а `Telemetry` для шлюза в `istio-ingress`. Адреса `dev-k8s.example.com`, `prod-k8s.example.com` и `prod-dr-k8s.example.com` заменяются при регистрации кластеров в Argo CD.

Все `Application` читают `main` и те же чарты, но разные `values-dev.yaml` и `values-prod.yaml`. Dev синхронизируется автоматически и исправляет отклонения от Git. Prod синхронизируется вручную после проверки версии; автоматическое удаление ресурсов выключено в обоих окружениях. Резервный prod-кластер получает те же чарты, но воркер запускается с `values-prod-standby.yaml` на нуле реплик. После переключения БД этот override убирается из Git и приложение синхронизируется. У prod API Argo CD игнорирует `Deployment.spec.replicas` и применяет `RespectIgnoreDifferences=true`: после первого создания число реплик меняет HPA. В dev HPA выключен, поэтому Argo CD держит одну реплику. Приложения мониторинга доставляют `ServiceMonitor`, `PodMonitor`, `Telemetry` и `PrometheusRule` из каталога `monitoring/`.

## SCRAPE: источники метрик

| Источник | Ресурс сбора | Селектор | Порт | Путь | interval |
| --- | --- | --- | --- | --- | --- |
| Метрики API | ServiceMonitor `notification-api` | Service `app.kubernetes.io/name=notification-api` в `notifications` | `metrics` (9090) | `/metrics` | 15s |
| Метрики воркера | ServiceMonitor `delivery-worker` | Service `app.kubernetes.io/name=delivery-worker` в `notifications` | `metrics` (9090) | `/metrics` | 15s |
| Istio proxy API | PodMonitor `notification-api-proxy` | Pod `app.kubernetes.io/name=notification-api` в `notifications` | `http-envoy-prom` (15090) | `/stats/prometheus` | 15s |
| Istio proxy воркера | PodMonitor `delivery-worker-proxy` | Pod `app.kubernetes.io/name=delivery-worker` в `notifications` | `http-envoy-prom` (15090) | `/stats/prometheus` | 15s |
| Входной шлюз Istio | PodMonitor `notifications-gateway` | Pod `istio=ingressgateway` в `istio-ingress` | `http-envoy-prom` (15090) | `/stats/prometheus` | 15s |

Prometheus выбирает ресурсы сбора в `monitoring` по метке `monitoring=notifications`; каждый монитор затем выбирает Service или Pod по селектору из таблицы. На порту `9090` действует исключение из mTLS, порт proxy `15090` отдаёт метрики непосредственно. Слияние метрик приложения и Istio proxy выключено, прежние ServiceMonitor из чартов убраны: один ряд собирается один раз. В самом коротком окне `rate[5m]` при интервале 15 с есть около 20 измерений.

## SLI и расходование бюджета

В [METRICS ДЗ №2](2-architecture.md#metrics-что-и-где-измеряем) для шлюза указаны условные `gateway_requests_total` и `gateway_request_duration_seconds_bucket`. Здесь используются реальные метрики Istio на шлюзе: `istio_requests_total` и `istio_request_duration_milliseconds_bucket`. `Telemetry` добавляет к ним метку `scenario=status` для `GET /v1/notifications/...`; значение ID в метку не попадает. В расчёт берётся только `reporter=source` в `istio-ingress`, чтобы не удваивать запросы с proxy API.

| НФТ из ДЗ №1 | SLO и окно | Бюджет ошибок | Ряд и файл правил | Бакет | Алерт | Окна и порог | severity |
| --- | --- | --- | --- | --- | --- | --- | --- |
| Доступность API ≥99,9% для GET статуса | ≥99,9% за 30 суток | 0,1%, до 450 тыс. из 450 млн GET | `notifications:status_availability_bad_ratio30d`, `monitoring/rules/status-slo.yaml` | — | `NotificationsStatusAvailabilityBurn` | 1 ч и 5 мин, >14,4× бюджета, то есть >1,44% плохих запросов в обоих окнах | `page` |
| Статус p99≤400 мс | ≥99% за 30 суток | 1%, до 4,5 млн из 450 млн GET | `notifications:status_latency_bad_ratio30d`, тот же файл | 250 мс | `NotificationsStatusLatencyBurn` | 1 ч и 5 мин, >14,4× бюджета, то есть >14,4% медленных запросов в обоих окнах | `page` |

Для доступности плохими считаются ответы 5xx и запросы с кодом 0 на шлюзе. Задержка считается по успешным ответам `200`. Для неё используется бакет до 250 мс с меткой `le="250.0"`: ближайший меньший к порогу 400 мс, поэтому проверка строже исходного SLO. Числа в таблице получены из прогноза 450 млн GET; правила считают доли по фактическому трафику. Алерты срабатывают только при превышении порога одновременно на длинном и коротком окнах. Prometheus загружает `PrometheusRule` по метке `monitoring=notifications`, Alertmanager получает сработавшие алерты.

В prod срок хранения Prometheus увеличен до 31 суток, том каждой реплики до 200 ГиБ. При оценке 100 тыс. активных рядов и сборе раз в 15 с за 31 сутки получится `100 000×4×60×24×31 = 17,86 млрд` образцов. При 2 байтах на образец и четырёхкратном запасе на индекс, WAL и другие метрики это около 143 ГБ на реплику, что помещается на 200 ГиБ. Реальное число рядов контролируется после запуска.

## Проверка

Из корня репозитория выполняется `bash scripts/check-operations.sh`. Скрипт проверяет оба окружения через `helm lint`, `helm template` и строгий `kubeconform`, манифесты Argo CD и `monitoring/` по схемам Kubernetes 1.34.0 и CRD из `datreeio/CRDs-catalog`, правила через `promtool check rules`, а также обновлённый `infra/platform/` через `tofu validate` и шаблонизацию закреплённых чартов. Использованы Helm 3.22.1, OpenTofu 1.13.11, kubeconform 0.8.0 и promtool 3.17.0. Проверка не создаёт кластер.

Тест `monitoring/tests/status-latency.yaml` задаёт 30% медленных ответов и проверяет срабатывание алерта и запись SLI. При 10% медленных ответов алерт не срабатывает. Он запускается через `promtool test rules` в том же скрипте.
