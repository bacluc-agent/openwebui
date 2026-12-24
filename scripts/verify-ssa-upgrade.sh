#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

grep -q 'helm upgrade --install --force-conflicts' .github/workflows/prod-deploy.yml
grep -q 'helm upgrade --install --force-conflicts' .github/workflows/test.yml

cluster="openwebui-ssa-test-$$"
tmp=$(mktemp -d)
trap 'kind delete cluster --name "$cluster" >/dev/null 2>&1 || true; rm -rf "$tmp"' EXIT

cp Chart.yaml Chart.lock values.yaml values-ha.yaml vshn-prod.yaml "$tmp/"
cp -r templates files "$tmp/"

helm dependency build "$tmp"

kind create cluster --name "$cluster" --kubeconfig "$tmp/kubeconfig" --wait 120s
export KUBECONFIG="$tmp/kubeconfig"
kubectl create ns vshn-nunki-openwebui-prod

common=(--namespace vshn-nunki-openwebui-prod --values "$tmp/values.yaml" --values "$tmp/values-ha.yaml" --values "$tmp/vshn-prod.yaml" --set backup.enabled=false --set redis.enabled=false)

annotations=$(helm template prod "$tmp" "${common[@]}" | yq 'select(.kind == "Ingress") | .metadata.annotations')
[[ "$(yq '."acme.cert-manager.io/http01-edit-in-place"' <<<"$annotations")" == "true" ]]
[[ "$(yq '."cert-manager.io/cluster-issuer"' <<<"$annotations")" == "letsencrypt-production" ]]

helm upgrade --install prod "$tmp" "${common[@]}"

kubectl get ingress prod-openwebui -n vshn-nunki-openwebui-prod -o json \
  | jq '.spec.rules[0].http.paths += [{path: "/.well-known/acme-challenge/token123", pathType: "Exact", backend: {service: {name: "cm-acme-http-solver-abc", port: {number: 8089}}}}]' \
  | kubectl replace --field-manager=cert-manager-challenges -f -

kubectl get ingress prod-openwebui -n vshn-nunki-openwebui-prod --show-managed-fields -o json \
  | jq -e '.metadata.managedFields[] | select(.manager == "cert-manager-challenges") | .fieldsV1["f:spec"]["f:rules"]' >/dev/null

if upgrade_err=$(helm upgrade prod "$tmp" "${common[@]}" --set openwebui.ingress.host=changed.example.org 2>&1); then
  echo "expected plain helm upgrade to fail with SSA conflict" >&2
  exit 1
fi
echo "$upgrade_err"
grep -Fq 'conflict with "cert-manager-challenges"' <<<"$upgrade_err"
grep -Fq '.spec.rules' <<<"$upgrade_err"

helm upgrade --install prod "$tmp" "${common[@]}" --force-conflicts --set openwebui.ingress.host=changed.example.org

kubectl get ingress prod-openwebui -n vshn-nunki-openwebui-prod --show-managed-fields -o json \
  | jq -e '[.metadata.managedFields[] | select(.fieldsV1["f:spec"]["f:rules"] != null) | .manager] == ["helm"]' >/dev/null

helm upgrade prod "$tmp" "${common[@]}" --set openwebui.ingress.host=changed.example.org

echo PASS
