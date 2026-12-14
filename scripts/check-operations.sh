#!/usr/bin/env bash
set -euo pipefail

ROOT=$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)
KUBECONFORM_BIN=${KUBECONFORM_BIN:-kubeconform}
PROMTOOL_BIN=${PROMTOOL_BIN:-promtool}
K8S_VERSION=1.34.0
CRD_SCHEMAS='https://raw.githubusercontent.com/datreeio/CRDs-catalog/main/{{.Group}}/{{.ResourceKind}}_{{.ResourceAPIVersion}}.json'
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT

cd "$ROOT"
bash scripts/check-platform.sh

for manifest in deploy/argocd/*.yaml monitoring/scrape/*.yaml monitoring/rules/*.yaml; do
  "$KUBECONFORM_BIN" -strict -kubernetes-version "$K8S_VERSION" \
    -schema-location default -schema-location "$CRD_SCHEMAS" \
    -summary "$manifest"
done

ruby -ryaml -e '
  rule = YAML.load_file(ARGV[0])
  File.write(ARGV[1], {"groups" => rule.fetch("spec").fetch("groups")}.to_yaml)
' monitoring/rules/status-slo.yaml "$TMP/prometheus-rules.yaml"
"$PROMTOOL_BIN" check rules "$TMP/prometheus-rules.yaml"

echo 'All operations checks passed.'
