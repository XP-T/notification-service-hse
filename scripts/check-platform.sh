#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
HELM_BIN=${HELM_BIN:-helm}
TOFU_BIN=${TOFU_BIN:-tofu}
KUBECONFORM_BIN=${KUBECONFORM_BIN:-kubeconform}
K8S_VERSION=1.34.0
ISTIO_REPO=https://blob.istio.io/istio-release/charts
PROM_REPO=https://prometheus-community.github.io/helm-charts
CRD_SCHEMAS='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

cd "$ROOT"
"$TOFU_BIN" fmt -check -recursive infra/terraform infra/platform

for chart in notification-api delivery-worker; do
  for env in dev prod; do
    chart_path="deploy/$chart"
    values="$chart_path/values-$env.yaml"
    "$HELM_BIN" lint "$chart_path" -f "$values"
    "$HELM_BIN" template "$chart" "$chart_path" -f "$values" \
      --namespace notifications --kube-version "$K8S_VERSION" > "$TMP/$chart-$env.yaml"
    "$KUBECONFORM_BIN" -strict -kubernetes-version "$K8S_VERSION" \
      -schema-location default -schema-location "$CRD_SCHEMAS" -summary \
      "$TMP/$chart-$env.yaml"
  done
done

"$HELM_BIN" lint deploy/delivery-worker \
  -f deploy/delivery-worker/values-prod.yaml \
  -f deploy/delivery-worker/values-prod-standby.yaml
"$HELM_BIN" template delivery-worker deploy/delivery-worker \
  -f deploy/delivery-worker/values-prod.yaml \
  -f deploy/delivery-worker/values-prod-standby.yaml \
  --namespace notifications --kube-version "$K8S_VERSION" > "$TMP/worker-standby.yaml"
"$KUBECONFORM_BIN" -strict -kubernetes-version "$K8S_VERSION" \
  -schema-location default -schema-location "$CRD_SCHEMAS" -summary \
  "$TMP/worker-standby.yaml"

for dir in infra/terraform infra/platform; do
  (cd "$dir" && "$TOFU_BIN" init -backend=false -input=false && "$TOFU_BIN" validate)
done

"$HELM_BIN" template istio-base base --repo "$ISTIO_REPO" \
  --version 1.32.1 --namespace istio-system \
  --set defaultRevision=default > "$TMP/istio-base.yaml"
for env in dev prod; do
  "$HELM_BIN" template istiod istiod --repo "$ISTIO_REPO" \
    --version 1.32.1 --namespace istio-system \
    -f "infra/platform/istiod-values-$env.yaml" > "$TMP/istiod-$env.yaml"
  "$HELM_BIN" template istio-ingressgateway gateway --repo "$ISTIO_REPO" \
    --version 1.32.1 --namespace istio-ingress \
    -f "infra/platform/gateway-values-$env.yaml" \
    --set service.loadBalancerIP=192.0.2.10 > "$TMP/gateway-$env.yaml"
  "$HELM_BIN" template monitoring kube-prometheus-stack --repo "$PROM_REPO" \
    --version 96.2.1 --namespace monitoring \
    -f "infra/platform/monitoring-values-$env.yaml" \
    --include-crds --kube-version "$K8S_VERSION" > "$TMP/monitoring-$env.yaml"

  for crd in prometheuses servicemonitors podmonitors prometheusrules; do
    rg -q "name: $crd.monitoring.coreos.com" "$TMP/monitoring-$env.yaml"
  done
  rg -q '^kind: Deployment$' "$TMP/monitoring-$env.yaml"
  rg -q '^kind: Prometheus$' "$TMP/monitoring-$env.yaml"
done

"$HELM_BIN" template monitoring-backup kube-prometheus-stack --repo "$PROM_REPO" \
  --version 96.2.1 --namespace monitoring \
  -f infra/platform/monitoring-values-backup.yaml \
  --include-crds --kube-version "$K8S_VERSION" > "$TMP/monitoring-backup.yaml"
rg -q '^kind: Prometheus$' "$TMP/monitoring-backup.yaml"

echo 'All local checks passed.'
