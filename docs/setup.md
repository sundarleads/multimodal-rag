# Multimodal RAG on DABs - setup

Run every command from the project root. All commands use the CLI profile
`DEFAULT`.

## 1. Before you start

You need:
- A Databricks workspace with Unity Catalog and serverless compute.
- The Databricks CLI, signed in with the profile `DEFAULT`.
- `jq` (the script `src/endpoints/ai_search/create.sh` uses it).
- Python 3.12, if you run notebooks or tests locally.
- The right to create tables, volumes, jobs and AI Search indexes in the
  catalog `doc_intelligence`.
- Access to the pay-per-token embedding model `databricks-gte-large-en`.
- A Unity AI Gateway model provider service for `gpt-5.4-mini` with the name
  `system_org_catalog.external_language_models.personal-openai-gpt-5-4-mini`.
  This repository does not create it. If you use another name, change it in
  `src/notebooks/02_silver_chunks.ipynb`.

## 2. Prepare the workspace

1. Set your workspace host in `databricks.yml` (targets `dev` and `prod`).
2. Make sure that the catalog `doc_intelligence` and the schema
   `doc_intelligence.multimodal_rag` exist.
3. Make sure that the volumes `source_docs`, `page_images` and `checkpoints`
   exist in that schema. The repository has no SQL file for them.
4. Run `src/sql/01_create_bronze_tables.sql` in the SQL editor.
5. Run `src/sql/02_create_silver_chunks.sql` in the SQL editor.
6. Create the AI Search index:

```bash
sh src/endpoints/ai_search/create.sh
```

The script creates the endpoint `hcsa_search_endpoint` only if it is
missing. It creates the index `silver_chunks_index` only if it is missing.
Then it shows the index status. It is safe to run again.

## 3. Deploy and run

1. Deploy the bundle:

```bash
databricks bundle deploy -t prod --profile DEFAULT
```

2. Upload your documents. Use the name `<doc_family>_v<version>.<ext>`
   (pdf, docx or pptx):

```bash
databricks fs cp <file> dbfs:/Volumes/doc_intelligence/multimodal_rag/source_docs/ --profile DEFAULT
```

3. Run the job:

```bash
databricks bundle run doc_rag_pipeline -t prod --profile DEFAULT
```

4. Run the checks in `tests/checks/02_silver_checks.sql` (SQL editor).
5. Follow `tests/checks/03_index_checks.md` to check the index. The index
   sync runs in the background, so the row count can lag a few minutes.

## 4. Local environment (optional)

1. Create a Python 3.12 virtual environment in `.venv`.
2. Install the packages: `pip install -r requirements.txt`.
3. Run the unit tests:

```bash
python3 -m unittest discover -s tests/unit -v
```

The notebooks run locally with Databricks Connect (profile `DEFAULT`,
serverless).

## 5. Evaluation (optional)

1. Run `tests/eval/sql/01_create_eval_schema.sql`, then `02` and `04`.
2. Upload the question sets to the volume:

```bash
databricks fs cp tests/eval/datasets/eval_questions_v2.csv \
  dbfs:/Volumes/doc_intelligence/rag_eval/eval_datasets/eval_questions_v2.csv --overwrite --profile DEFAULT
```

3. Do the same for `eval_questions_v1.csv`.
4. Run `tests/eval/sql/03_load_eval_questions.sql`.
5. Run `tests/eval/retrieval_eval.ipynb` by hand. See `tests/eval/EVAL_PLAN.md`.

The question sets match the sample documents of a housing agency. For your
own documents, write a new question set.

## 6. Debug one document

```bash
databricks bundle run doc_rag_pipeline -t prod --profile DEFAULT \
  --only silver_chunks --notebook-params debug_doc_name=<doc_name>
```

Silver skips documents that it already processed. Delete the rows of that
document in `silver_chunks` first.

## 7. Reset silver

Do this after a change to a prompt or to the chunker.

1. Delete the rows in `silver_chunks` (all rows, or the affected `doc_id`
   values).
2. Remove the silver checkpoint:

```bash
databricks fs rm -r dbfs:/Volumes/doc_intelligence/multimodal_rag/checkpoints/silver_chunks --profile DEFAULT
```

3. Run the job again.

Never change bronze or its checkpoint.
