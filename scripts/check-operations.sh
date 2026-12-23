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

ruby -ryaml -e '
  test = YAML.load_file(ARGV[0])
  test["rule_files"] = [ARGV[1]]
  File.write(ARGV[2], test.to_yaml)
' monitoring/tests/status-latency.yaml "$TMP/prometheus-rules.yaml" "$TMP/status-latency-test.yaml"
"$PROMTOOL_BIN" test rules "$TMP/status-latency-test.yaml"

echo 'All operations checks passed.'
