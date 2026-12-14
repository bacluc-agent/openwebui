#!/bin/sh

set -eu

key="openwebui/config-hash"
current=$(
  for ref in $WATCH_REFS; do
    kubectl get "$ref" -o jsonpath='{.data}' --ignore-not-found
  done | sha256sum | cut -d' ' -f1
)
resource="deploy/$DEPLOYMENT_NAME"
if ! kubectl get "$resource" >/dev/null 2>&1; then
  resource="statefulset/$DEPLOYMENT_NAME"
fi
previous=$(kubectl get "$resource" -o jsonpath="{.metadata.annotations.openwebui/config-hash}" --ignore-not-found)
if [ "$current" != "$previous" ] && [ "$previous" != "" ]; then
  kubectl rollout restart "$resource"
fi
kubectl annotate "$resource" "$key=$current" --overwrite
