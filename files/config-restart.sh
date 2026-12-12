#!/bin/sh

set -eu

key="$ANNOTATION_KEY"
current=$(
  for ref in $WATCH_REFS; do
    kubectl get "$ref" -o jsonpath='{.data}' --ignore-not-found
  done | sha256sum | cut -d' ' -f1
)
resource="deploy/$DEPLOYMENT_NAME"
if ! kubectl get "$resource" >/dev/null 2>&1; then
  resource="statefulset/$DEPLOYMENT_NAME"
fi
previous=$(kubectl get "$resource" -o go-template="{{if .metadata.annotations}}{{with index .metadata.annotations \"$key\"}}{{.}}{{end}}{{end}}" --ignore-not-found)
if [ "$current" != "$previous" ] && [ "$previous" != "" ]; then
  kubectl rollout restart "$resource"
fi
kubectl annotate "$resource" "$key=$current" --overwrite
