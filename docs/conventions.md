# Project conventions

This file tells you how to lay out, name and write the files in `doc_rag`. Follow these rules when you add a layer, a notebook or a SQL file.

## Folder layout

```
README.md                    what the accelerator is, quick start, folder map
docs/                        product docs: guide.md, setup.md, conventions.md (this file)
databricks.yml               bundle root: targets, sync excludes
resources/
  doc_rag_job.yml            the job, doc_rag_pipeline (one task per layer)
src/
  notebooks/                 pipeline code, run by the job
    01_bronze_parse.ipynb
    02_silver_chunks.ipynb
    03_silver_chunks_index_sync.ipynb
  sql/                       DDL, run once by hand in number order
    01_create_bronze_tables.sql
    02_create_silver_chunks.sql
  endpoints/                 serving / AI Search objects, created once by hand (not deployed)
    ai_search/  <object>.json + create.sh
    serving/    <object>.json + create.sh
tests/                       everything run by hand (deployed, never referenced by a job)
  checks/                    run checks per layer
    02_silver_checks.sql
    03_index_checks.md
  eval/                      retrieval evaluation
    EVAL_PLAN.md
    retrieval_eval.ipynb
    datasets/                question sets (CSV)
    sql/                     eval schema and table DDL, run once in number order
  unit/                      unit tests
cost/
  notebooks/                 cost analysis (spec/cost-tracking-v1.md), run by hand, read only (deployed, never run by a job)
spec/multimodal-rag-v1.md    the pipeline specification (deployed for reading)
spec/cost-tracking-v1.md     the cost tracking specification
requirements.txt             local .venv (Databricks Connect) dependencies
```

- The code that the job runs is in `src/notebooks/`. `src/sql/` and `src/endpoints/` hold one-time setup. `spec/`, `tests/` and `cost/` are deployed so they can be read and run in the workspace, but no job may run anything in `tests/` or `cost/`. Only `src/endpoints/` is excluded from bundle sync (`sync.exclude`).
- Cost notebooks (`cost/notebooks/NN_*.ipynb`) follow the notebook standard except that result cells (`.show()`) are allowed; their `NN` is their step order in `spec/cost-tracking-v1.md`, not a layer number.
- Do not put loose files in `src/`. Put each file in one of the subfolders.

## Numbering and naming

- **The two-digit prefix is the layer number**, which is also the run order: `01` bronze, `02` silver, `03` index. The next layer is `04`. Files for one layer share the number across folders: `02_silver_chunks.ipynb`, `02_create_silver_chunks.sql`, `02_silver_checks.sql`.
- **All names are lowercase `snake_case`.** No spaces or hyphens.

| What | Pattern | Example |
|---|---|---|
| Notebook | `NN_<task_key>.ipynb` | `02_silver_chunks.ipynb` (task `silver_chunks`) |
| DDL | `NN_create_<table or layer>_tables.sql` | `01_create_bronze_tables.sql` |
| Check | `NN_<layer>_checks.sql` (or `.md` for CLI checks) | `03_index_checks.md` |
| Endpoint config | `src/endpoints/<service>/<object_name>.json` | `ai_search/silver_chunks_index.json` |
| Job task | `task_key` = notebook name without the prefix | `silver_chunks_index_sync` |
| Table | `<layer>_<content>` | `silver_chunks` |
| Checkpoint | `checkpoints/<table>/` | `checkpoints/silver_chunks/` |

- **Experiments (variants of a layer)** keep the layer number and add a suffix to every name (notebook, DDL, checks, table, index, checkpoint), e.g. `02_silver_chunks_v2.ipynb` and table `silver_chunks_v2`. They run in their own job file and never change the main job or its tables. A shared notebook gets a widget whose default keeps the main behaviour (`index_name` in `03_silver_chunks_index_sync.ipynb`). After a variant is promoted or dropped, all its objects and files are deleted.
- **Job task keys never change** when a file is renamed. This keeps the run history continuous.
- **The notebook's `notebookName` metadata equals its file name** without `.ipynb`.

## Notebook standard

Cells, in this order:

1. **Title (markdown).** `# <Layer>: <purpose>`, then what the notebook reads and writes, its job task, and its parameters.
2. **`%pip install`** (only if needed). Pin versions, and use the same pins in `requirements.txt`.
3. **Setup.** Reuse `spark` if it's defined, else build `DatabricksSession.builder.profile("DEFAULT").serverless(True)`. Use `WorkspaceClient()` on Databricks and `WorkspaceClient(profile="DEFAULT")` locally. Set `spark.sql.session.timeZone` to `Asia/Singapore`.
4. **Parameters.** Read widgets, with defaults equal to the job's `base_parameters`.
5. **Constants.** `UPPER_CASE`, with full three-part table names and volume/checkpoint paths.
6. **Logic.** Functions, with each group preceded by a `### <topic>` markdown cell explaining *why*, especially non-obvious constraints.
7. **`### Run`** (last). Starts the stream or does the one action.

Rules:
- **Pipeline logic only.** No report, sample-row, row-count or verification cells, and no prints. Checks go in `tests/checks/`.
- **Fail loudly.** Raise on a real error. Never print and continue.
- **Must run in both places:** locally (`.venv`, Databricks Connect) and on Databricks. To look at data during development, use `.show()` (`display()` does not work locally). Remove it before you commit.
- **Safe to retry.** Serverless retries failed tasks, so a rerun must not corrupt data.
- **Per-document Python work runs on the workers** (`groupBy(...).applyInPandas`). Never collect it to the driver. Keep the logic in one pure function (no Spark, no network). Test that function locally as plain Python. Local Databricks Connect cannot start Python UDFs in this workspace, so test the `applyInPandas` path on Databricks.
- **Debug parameters default to off** (`max_figures = 0`, `debug_doc_name = ""`) and are never committed otherwise. A debug run that processes a subset uses a batch read, never the stream, so the checkpoint does not move.
- **No secrets in code.** Take tokens at runtime from `WorkspaceClient` and never print them.
- **Python style.** `snake_case` functions and variables, `UPPER_CASE` constants, imports at the top of the cell that needs them.

## SQL standard

- **Header comment block.** What the file creates, which notebook writes the table, and that it is run by hand.
- **Keywords.** Uppercase keywords, `snake_case` names, and always full three-part names (`doc_intelligence.multimodal_rag.<table>`).
- **Safe to re-run.** Use `CREATE TABLE IF NOT EXISTS`.
- **Comments on everything.** Every column and every table has a `COMMENT`.
- **Check files.** Put numbered sections in check files, e.g. `-- 1. <what> (expect <result>)`, and start them with `SET TIME ZONE 'Asia/Singapore';`.

## Adding a layer (e.g. `04` gold)

1. `src/sql/04_create_<...>.sql`, run once by hand.
2. `src/notebooks/04_<task_key>.ipynb`, following the notebook standard.
3. A task in `resources/doc_rag_job.yml` that depends on the previous layer's task.
4. `tests/checks/04_<layer>_checks.sql`.
5. A section in `spec/multimodal-rag-v1.md`.
