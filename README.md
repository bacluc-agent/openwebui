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

## Release

- **Labels**: use `bump:patch`, `bump:minor`, or `bump:major` on a PR to control the next version. Renovate PRs are labeled `renovate,dependency,bump:*` (and `renovate,dependency` for `.github/**` / `scripts/**` changes). Create these labels in the repository settings.
- **Auto release tag**: when a labeled PR is merged/updated, the `Autorelease` workflow (`.github/workflows/auto-release.yaml`) creates the next `v*` tag via `projectsyn/pr-label-tag-action`. It triggers only the `Publish Helm Chart` and `Build and preview deployment to prod` workflows.
- **Helm chart publish**: the `Publish Helm Chart` workflow (`.github/workflows/helm-release.yml`) runs on `v*` tags (and `workflow_dispatch`). It derives the chart version from the tag (or `Chart.yaml` on manual runs), packages the chart, and pushes it to `oci://ghcr.io/vshn/openwebui`.
- **GitHub Release**: the `Release` workflow (`.github/workflows/release.yaml`) runs on `v*` tags from any branch/tag, builds a changelog from PR labels (`.github/changelog-configuration.json`), and creates a GitHub Release (tags containing `-rc` are marked as prereleases).
