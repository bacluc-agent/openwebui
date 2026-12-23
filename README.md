# Deployment of OpenWebUI for VSHN

## Required GitHub Action secrets and variables:

| Key                                    | Type     | Description                                                                                                                                                                    |
| -------------------------------------- | -------- | ------------------------------------------------------------------------------------------------------------------------------------------------------------------------------ |
| KUBECONFIG_TEST                        | Secret   | Kubeconfig for deployment                                                                                                                                                      |
| APPFLOW_DATABASE_HOST                  | Secret   | Database host                                                                                                                                                                  |
| APPFLOW_DATABASE_NAME                  | Secret   | Database name                                                                                                                                                                  |
| APPFLOW_DATABASE_PASSWORD              | Secret   | Database user password                                                                                                                                                         |
| APPFLOW_DATABASE_PORT                  | Secret   | Database port                                                                                                                                                                  |
| APPFLOW_DATABASE_USER                  | Secret   | Database user                                                                                                                                                                  |
| APPFLOW_FILES_ACCESS_KEY               | Secret   | S3 access key ID used by Open WebUI to store files in the configured object-storage bucket (passed through as FILES_ACCESS_KEY).                                               |
| APPFLOW_FILES_SECRET_KEY               | Secret   | S3 secret access key matching the access key ID, used by Open WebUI to authenticate to the file-storage bucket.                                                                |
| APPFLOW_WEBUI_SECRET_KEY               | Secret   | Openwebui secret key that all replica have the same key.                                                                                                                       |
| APPFLOW_OPENAI_API_KEYS                | Secret   | API key for the primary LLM provider, a LiteLLM OpenAI-compatible endpoint; exposed to Open WebUI as `OPENAI_API_KEYS`.                                                        |
| APPFLOW_EMBEDDING_OPENAI_API_KEY       | Secret   | API key for the RAG embedding model; exposed as `EMBEDDING_OPENAI_API_KEY`.                                                                                                    |
| APPFLOW_EMBEDDING_OPENAI_API_BASE_URL  | Variable | Base URL of the RAG embedding model; exposed as `EMBEDDING_OPENAI_API_BASE_URL`.                                                                                               |
| APPFLOW_EXTERNAL_RERANKER_API_KEY      | Secret   | API key for the reranker model; exposed as `EXTERNAL_RERANKER_API_KEY`.                                                                                                        |
| APPFLOW_EXTERNAL_RERANKER_URL          | Variable | URL of the external reranker model; exposed as `EXTERNAL_RERANKER_URL`.                                                                                                        |
| APPFLOW_ENABLE_WEB_SEARCH_CONFIRMATION | Variable | Set to `True` in the GitHub environments where users must confirm before a web search runs (the "ask before web search" feature); exposed as `ENABLE_WEB_SEARCH_CONFIRMATION`. |
| APPFLOW_AUDIO_STT_OPENAI_API_KEY       | Secret   | API key for the speech-to-text (STT) audio model; exposed as `AUDIO_STT_OPENAI_API_KEY`.                                                                                       |
| APPFLOW_AUDIO_STT_OPENAI_API_BASE_URL  | Variable | Base URL of the speech-to-text (STT) audio model; exposed as `AUDIO_STT_OPENAI_API_BASE_URL`.                                                                                  |
| APPFLOW_AUDIO_TTS_OPENAI_API_KEY       | Secret   | API key for the text-to-speech (TTS) audio model; exposed as `AUDIO_TTS_OPENAI_API_KEY`.                                                                                       |
| APPFLOW_AUDIO_TTS_OPENAI_API_BASE_URL  | Variable | Base URL of the text-to-speech (TTS) audio model; exposed as `AUDIO_TTS_OPENAI_API_BASE_URL`.                                                                                  |
| APPFLOW_IMAGES_OPENAI_API_KEY          | Secret   | API key for the image generation model; exposed as `IMAGES_OPENAI_API_KEY` (note the plural `IMAGES_`).                                                                        |
| APPFLOW_IMAGES_OPENAI_API_BASE_URL     | Variable | Base URL of the image generation model; exposed as `IMAGES_OPENAI_API_BASE_URL`.                                                                                               |

## Configuration

Non-secret and non environment dependent settings can be set here: [env-vars.yaml](templates/env-vars.yaml).
`APPFLOW_` prefixed variables are added to this secret here: [env-secret.yaml](templates/env-secret.yaml), they are directly available in the container with and without the `APPFLOW_` prefix.

The base URL of the primary LLM provider is configured in [values.yaml](values.yaml) under `openwebui.openaiBaseApiUrls`. The open-webui chart renders that list as the container variable `OPENAI_API_BASE_URLS` (a `;`-separated list) and reads `OPENAI_API_KEYS` from the key `OPENAI_API_KEYS` of the secret `openwebui-pipeline-secrets` (`openwebui.openaiApiKeysExistingSecret`), which is where `APPFLOW_OPENAI_API_KEYS` ends up.

The RAG embedding and reranker connections additionally need their engine and model selected: set the GitHub variables `APPFLOW_EMBEDDING_ENGINE` to `openai` and `APPFLOW_EMBEDDING_MODEL` to the embedding model name (exposed as `EMBEDDING_ENGINE` and `EMBEDDING_MODEL`), and `APPFLOW_RERANKING_ENGINE` to `external` and `APPFLOW_RERANKING_MODEL` to the reranker model name (exposed as `RERANKING_ENGINE` and `RERANKING_MODEL`).

`ENABLE_WEB_SEARCH_CONFIRMATION` (and the other listed settings that Open WebUI treats as [ConfigVars](https://docs.openwebui.com/reference/env-configuration/)) is persisted in the Open WebUI database on first start. Enabling or changing such a setting later via the environment has no effect on its own; change it in the Open WebUI settings or set `RESET_CONFIG_ON_START=True` once.

The audio and image models additionally need their engines enabled/selected: set the GitHub variables `APPFLOW_AUDIO_STT_ENGINE` to `openai` and `APPFLOW_AUDIO_TTS_ENGINE` to `openai` (exposed as `AUDIO_STT_ENGINE` and `AUDIO_TTS_ENGINE`), and `APPFLOW_ENABLE_IMAGE_GENERATION` to `True` and `APPFLOW_IMAGE_GENERATION_ENGINE` to `openai` (exposed as `ENABLE_IMAGE_GENERATION` and `IMAGE_GENERATION_ENGINE`). The image/audio settings are also ConfigVars persisted in the Open WebUI database on first start, so enabling or changing them later may require `RESET_CONFIG_ON_START=True` once.
