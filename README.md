# Deployment of OpenWebUI for VSHN

## Required GitHub Action secrets and variables:

| Key                       | Type   | Description                                                                                                                      |
| ------------------------- | ------ | -------------------------------------------------------------------------------------------------------------------------------- |
| KUBECONFIG_TEST           | Secret | Kubeconfig for deployment                                                                                                        |
| APPFLOW_DATABASE_HOST     | Secret | Database host                                                                                                                    |
| APPFLOW_DATABASE_NAME     | Secret | Database name                                                                                                                    |
| APPFLOW_DATABASE_PASSWORD | Secret | Database user password                                                                                                           |
| APPFLOW_DATABASE_PORT     | Secret | Database port                                                                                                                    |
| APPFLOW_DATABASE_USER     | Secret | Database user                                                                                                                    |
| APPFLOW_FILES_ACCESS_KEY  | Secret | S3 access key ID used by Open WebUI to store files in the configured object-storage bucket (passed through as FILES_ACCESS_KEY). |
| APPFLOW_FILES_SECRET_KEY  | Secret | S3 secret access key matching the access key ID, used by Open WebUI to authenticate to the file-storage bucket.                  |
| APPFLOW_WEBUI_SECRET_KEY  | Secret | Openwebui secret key that all replica have the same key.                  |

## Configuration

Non-secret and non environment dependent settings can be set here: [env-vars.yaml](templates/env-vars.yaml).
`APPFLOW_` prefixed variables are added to this secret here: [env-secret.yaml](templates/env-secret.yaml), they are directly available in the container with and without the `APPFLOW_` prefix.
K8up PreBackupPod backup/restore procedure (local minikube + garage + k8up): [docs/prebackup-local-testing.md](docs/prebackup-local-testing.md).
