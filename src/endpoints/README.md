# Endpoints and indexes

Reference configs and CLI commands for objects created ONCE by hand (not by
the job). One JSON per object, in the format the CLI takes with `--json @file`.
No secrets in these files - only secret references. This folder is excluded
from bundle sync. Run every command from the project root.

## AI Search (formerly Vector Search) - `ai_search/`

| Object | File | Notes |
|---|---|---|
| Endpoint `hcsa_search_endpoint` | `hcsa_search_endpoint.json` | Compute. STANDARD. Already exists and is SHARED with other projects. Free Edition allows one endpoint. Never delete. |
| Index `doc_intelligence.multimodal_rag.silver_chunks_index` | `silver_chunks_index.json` | Data. Delta Sync, TRIGGERED, embeds `chunk_to_embed` with `databricks-gte-large-en`, key `chunk_id`, `section` and `context` in `columns_to_sync` (spec 3.2). Refreshed by job task `silver_chunks_index_sync`. |

```bash
sh src/endpoints/ai_search/create.sh                          # create the index if missing, else show status
databricks vector-search-endpoints get-endpoint hcsa_search_endpoint --profile DEFAULT
databricks vector-search-indexes get-index doc_intelligence.multimodal_rag.silver_chunks_index --profile DEFAULT
databricks vector-search-indexes sync-index doc_intelligence.multimodal_rag.silver_chunks_index --profile DEFAULT   # manual refresh
databricks vector-search-indexes delete-index doc_intelligence.multimodal_rag.silver_chunks_index --profile DEFAULT # only if rebuilding
```

## Model serving - `serving/`

| Object | File | Notes |
|---|---|---|
| Endpoint `openai-byok` | `openai_byok_endpoint.json` | Legacy external model (OpenAI, own key via secret `doc_rag/openai_key`). NOT used by the pipeline: `ai_query` rejects images on it (no `image_input` capability). Figures use the Unity AI Gateway provider service from Python instead. Kept for reference. |

```bash
sh src/endpoints/serving/create.sh
databricks serving-endpoints get openai-byok --profile DEFAULT
databricks serving-endpoints delete openai-byok --profile DEFAULT
```
