# Multimodal RAG on DABs

A Databricks pipeline that turns your documents into a search index for an AI assistant.

An AI assistant must answer from the real content of your documents, and
that content includes tables, charts, diagrams and photos. Plain text
search misses most of it. This accelerator parses PDF, DOCX and PPTX files,
makes search chunks from text, tables and figures, and keeps them in an AI
Search index. It is one Databricks bundle with one serverless job.

## What it does

| Step | Result |
|---|---|
| Parse | `ai_parse_document` reads each file. Files with a wrong name are rejected. |
| Chunk | Text and tables become chunks of about 1,200 characters. A chunk never crosses a section. |
| Describe figures | A vision model (`gpt-5.4-mini` through the Unity AI Gateway) writes a structured description of each figure. A number check compares it with the OCR text. |
| Add context | One context sentence per chunk makes search more accurate. |
| Index | An AI Search Delta Sync index embeds the chunks with `databricks-gte-large-en`. |
| Versions | `is_latest` marks the latest version of each document. |
| Measure | Retrieval evaluation (Hit@k, MRR) and cost notebooks. |

## What you need

- A Databricks workspace with Unity Catalog and serverless compute. The
  pipeline was built and tested on Databricks Free Edition.
- The Databricks CLI with the profile `DEFAULT`, and `jq`.
- A Unity AI Gateway model provider service for `gpt-5.4-mini`.
- Access to the embedding model `databricks-gte-large-en`.
- The right to create tables, volumes, jobs and AI Search indexes in the
  catalog `doc_intelligence`.
- Python 3.12, only to run notebooks or tests locally.

## Quick start

1. Set your workspace host in `databricks.yml`.
2. Run `src/sql/01_create_bronze_tables.sql` and `src/sql/02_create_silver_chunks.sql`.
3. Run `sh src/endpoints/ai_search/create.sh` to create the index.
4. Run `databricks bundle deploy -t prod --profile DEFAULT`.
5. Upload files named `<doc_family>_v<version>.<ext>` to the `source_docs` volume.
6. Run `databricks bundle run doc_rag_pipeline -t prod --profile DEFAULT`.

The full steps, with the prerequisites, are in [docs/setup.md](docs/setup.md).

## Folder map

| Path | Content |
|---|---|
| `databricks.yml` | Bundle `doc_rag`: targets and sync rules |
| `resources/` | The job `doc_rag_pipeline` (`doc_rag_job.yml`) |
| `src/notebooks/` | Pipeline notebooks: bronze, silver, index sync |
| `src/sql/` | Table DDL, run one time by hand |
| `src/endpoints/` | AI Search and serving configs, created one time by hand |
| `tests/checks/` | Run checks for silver and the index |
| `tests/eval/` | Retrieval evaluation: plan, notebook, question sets, SQL |
| `tests/unit/` | Unit tests for the figure number check |
| `cost/notebooks/` | Cost analysis from the system tables |
| `spec/` | Design specifications |
| `docs/` | Guide, setup and conventions |
| `requirements.txt` | Python packages for the local environment |
| `LICENSE`, `NOTICE`, `CHANGELOG.md` | Licence, third-party parts, versions |

## Docs

- [Guide](docs/guide.md): what it does, how it works, its limits.
- [Setup](docs/setup.md): deploy and run.
- [Conventions](docs/conventions.md): layout, names and coding rules.
- [Pipeline specification](spec/multimodal-rag-v1.md): the design of version 1.
- [Cost tracking specification](spec/cost-tracking-v1.md): how to measure cost.
- [Evaluation plan](tests/eval/EVAL_PLAN.md): method and current result.

## Licence

Copyright (c) 2026 Yougasundar Panneer Selvam. All rights reserved. No use without written permission. See LICENSE and NOTICE.
