# Multimodal RAG on DABs - guide

## Purpose

Multimodal RAG on DABs turns your own documents into a search index for an
AI assistant. It reads PDF, DOCX and PPTX files. It makes search chunks from
the text, the tables and the figures. A vision model writes a description
of each figure, so charts, diagrams and photos are also searchable. The
pipeline is one Databricks bundle (`doc_rag`) with one job.

## Who uses it

- Data engineers who deploy and run the pipeline.
- AI engineers who build an answer agent on the index.
- Solution architects who show document AI on Databricks to a customer.

## How it works

1. You put files in the `source_docs` volume. Each file name must follow
   the naming standard `<doc_family>_v<version>.<ext>` (for example
   `agency_annual_report_fy23_v1.pdf`).
2. The job `doc_rag_pipeline` starts. You start it by hand: it has no
   schedule.
3. Task `bronze_parse` reads new files with Auto Loader. It rejects files
   with a wrong name into `bronze_rejected_files`. It parses each correct
   file with `ai_parse_document` and appends the result to
   `bronze_parsed_docs`. Page images go to the `page_images` volume.
4. Task `silver_chunks` streams the new bronze rows. A chunker on the
   workers cuts the text and tables into chunks of about 1,200 characters
   (maximum 2,000). A chunk never crosses a section. Each table is its own
   chunk, as a markdown table.
5. The same task crops each figure that is large enough (2% of the page or
   more). It sends the crop, the page context and the OCR text to
   `gpt-5.4-mini` through the Unity AI Gateway. The model writes a
   structured description. A number check in code compares the numbers in
   the description with the OCR text and retries one time on a mismatch.
6. The same task asks the model for one context sentence per text or table
   chunk. The context sentence goes into the embedded text only. The text
   for the answer model stays source text.
7. The task replaces the rows of each processed document in `silver_chunks`
   and sets `is_latest` for each document family.
8. Task `silver_chunks_index_sync` starts a sync of the AI Search (Vector
   Search) index `silver_chunks_index`. The index embeds the changed rows
   with `databricks-gte-large-en` in the background.
9. An agent or a person queries the index with HYBRID search (keyword and
   similarity). The filter `{"is_latest": true}` returns only the latest
   version of each document.

## What it creates

All objects are in `doc_intelligence.multimodal_rag`, except the evaluation
objects.

| Object | Type | Content |
|---|---|---|
| `bronze_parsed_docs` | Delta table, append-only | One row per parsed file, with the full `ai_parse_document` output |
| `bronze_rejected_files` | Delta table | Files that failed the naming standard |
| `silver_chunks` | Delta table, Change Data Feed on | One row per text, table or figure chunk (29 columns) |
| `silver_chunks_index` | AI Search Delta Sync index | Embeddings of `chunk_to_embed`, on the endpoint `hcsa_search_endpoint` |
| `source_docs` | Volume | Input files |
| `page_images` | Volume | Page images and figure crops (PNG) |
| `checkpoints` | Volume | Stream state for bronze and silver |
| `doc_rag_pipeline` | Lakeflow job, serverless | Tasks `bronze_parse`, `silver_chunks`, `silver_chunks_index_sync` |
| `doc_intelligence.rag_eval` | Schema (optional) | Evaluation questions and retrieval results |

## Databricks features it uses

- Declarative Automation Bundles (DABs) for the job and its deployment.
- Lakeflow Jobs on serverless compute.
- Auto Loader (`binaryFile`) and Structured Streaming with `availableNow`.
- `ai_parse_document` (version 2.0) for layout, text, tables and figures.
- Unity AI Gateway model provider service for `gpt-5.4-mini` (OpenAI client).
- AI Search (Vector Search): Delta Sync index, managed embeddings,
  HYBRID queries.
- Delta Lake: Change Data Feed, `INSERT ... REPLACE WHERE`, `MERGE`.
- Unity Catalog tables and volumes, and the Files API.
- System tables (`system.billing`, `system.ai_gateway`, `system.serving`)
  for cost tracking in `cost/notebooks/`.

## Security

- The pipeline gets a Databricks token at run time from the Databricks SDK
  (`WorkspaceClient`). The code does not store, log or print the token.
- The repository has no secrets. The legacy `openai-byok` endpoint config
  uses a secret reference (`{{secrets/doc_rag/openai_key}}`) only.
- Bronze is append-only. The operating rules in the spec forbid DROP,
  DELETE, TRUNCATE and ALTER on bronze.
- The cost notebooks are read only. No job runs the files in `tests/` or
  `cost/`.
- The `prod` target gives `CAN_MANAGE` to the group `users`. Change this in
  `databricks.yml` if fewer people must manage the job.

## Limits

- The pipeline was built and tested on Databricks Free Edition. Free
  Edition allows one AI Search endpoint. The pipeline uses a shared
  endpoint, `hcsa_search_endpoint`.
- The Databricks reranker is not available on this workspace. An optional
  LLM reranker is in the evaluation notebook only.
- The repository has no answer agent. Stage 2 of the evaluation (answers)
  is not built.
- File names must follow the naming standard. A re-uploaded file with the
  same name is not processed again. Upload a new version as `_v<n+1>`.
- Local Databricks Connect cannot run Python UDFs in this workspace. Test
  the chunker locally as plain Python. Test the `applyInPandas` path on
  Databricks.
- Catalog, schema, volume and endpoint names are fixed in the code and the
  SQL files.
- The figure page context stops at 1,500 characters, so text late on a
  dense page can be cut off.
- Artist's impressions are classed as `photo`.
- List and multi-part answers are not always retrieved.
- The current retrieval result is in `tests/eval/EVAL_PLAN.md`, section 5.

See `spec/multimodal-rag-v1.md` for the full design.
