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

## Database migrations

Open WebUI schema migrations run once per release through a Helm `pre-install,pre-upgrade` hook Job (`templates/db-migration-job.yaml`). The Job uses the same image as the main workload and the same database configuration from `.Values.env`: either `DATABASE_URL` or all of `DATABASE_HOST`, `DATABASE_PORT`, `DATABASE_NAME`, `DATABASE_USER`, and `DATABASE_PASSWORD`. `WEBUI_SECRET_KEY` is required.

The Job runs with `backoffLimit: 6`, `activeDeadlineSeconds: 900`, and `PGCONNECT_TIMEOUT=5`, so a failed migration blocks the release instead of starting pods against an outdated schema. The main workload sets `ENABLE_DB_MIGRATIONS=False` to prevent every replica from running migrations on startup. Both [values.yaml](values.yaml) and [vshn-test.yaml](vshn-test.yaml) set this flag because Helm replaces list values such as `openwebui.extraEnvVars` instead of merging them.

Operator notes:

- A failed hook Job is kept for inspection; check its logs, fix the cause, and re-run `helm upgrade`.
- `helm upgrade --no-hooks` skips the migration and should only be used when the schema is already current.
- Rolling back to an earlier release does not downgrade the database schema.
- A pre-install hook runs before regular resources are created, so the Job does not depend on the `openwebui-vars` ConfigMap or `openwebui-pipeline-secrets` Secret.
