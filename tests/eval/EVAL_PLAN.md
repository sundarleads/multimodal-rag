# doc_rag - evaluation plan

This plan measures the QUALITY of the RAG pipeline against a fixed question
set. This is evaluation, not unit testing:
- **Unit tests** (`tests/unit/`) check that the code behaves correctly
  (for example, the naming regex rejects `Test File.pdf`).
- **Evaluation** (this document) measures how well search and answers work
  on real documents.

The pipeline design is in `spec/multimodal-rag-v1.md`. This file covers
evaluation only: the method (sections 0-4) and the current result
(section 5).

## 0. Rules

- Nothing here runs in the production job. Run the eval notebook by hand
  (Databricks Connect, or on Databricks). `tests/` is deployed with the
  bundle, so you can run it in the workspace. No job may refer to `tests/`.
- The question set has versions (`eval_questions_v<n>.csv`). Never edit a
  published version. Add a new version, so that old results stay comparable.
- Each run appends its rows to `retrieval_results`. Compare runs by `run_id`.
- Do not promise zero misses. Report failures by category.

## 1. Layout

```
tests/eval/
  EVAL_PLAN.md
  retrieval_eval.ipynb                 stage 1 (run by hand)
  datasets/eval_questions_v<n>.csv     question sets (source of truth)
  sql/01_create_eval_schema.sql        schema + volume
  sql/02_create_eval_questions.sql     question table DDL
  sql/03_load_eval_questions.sql       load a CSV from the volume into the table
  sql/04_create_retrieval_results.sql  stage 1 results table DDL
```
Run the SQL files one time by hand, in number order.

## 2. Objects

| Object | Name |
|---|---|
| Schema | `doc_intelligence.rag_eval` |
| Volume (uploaded datasets) | `doc_intelligence.rag_eval.eval_datasets` |
| Question table | `doc_intelligence.rag_eval.eval_questions` (v1 and v2 rows, 34 each) |
| Results table (stage 1) | `doc_intelligence.rag_eval.retrieval_results` (append-only, one row per question per run) |

## 3. Datasets

### `eval_questions_v1` (34 questions)

The questions come from the 4 source PDFs directly (not from silver). Thus
the set is independent of the pipeline that it tests.

| Column | Meaning |
|---|---|
| question_id | Q01..Q34 |
| question | natural-language question |
| expected_answer | answer as found in the PDF |
| doc_family | family that holds the answer; `a|b` when two are necessary |
| page_numbers | PDF page numbers (= silver `page_id + 1`), comma-separated; for multi-doc questions `family:page;family:page` |
| alt_sources | other places with the same answer, `family:page;...` (a hit there also counts) |
| evidence_type | text / table / kpi_figure / chart / infographic |
| evidence_quote | exact words from the page |
| difficulty | easy / medium / hard |
| notes | traps, version confusion, and similar |

The table adds: `dataset_version`, `loaded_at`, `loaded_by`.

Known gaps: there are no photo or diagram questions (the source documents
have no architecture diagrams). Add a document with many diagrams in a
later version.

### `eval_questions_v2` (34 questions, CURRENT)

A copy of v1 with page corrections only. Each page was checked against the
bronze elements (value searched in `parsed`):
- Q09: the value `Land 8,275 54` is in the breakdown table on page 38 (table
  element 469). Page 38 stays.
- Q34: fy23 18,450 is on pages 5, 8 and 9, so the fy23 pages are 5,8,9.
  fy22 23,782 is on page 5 only.
- Q01: 18,450 is on pages 5, 8 and 9. The pages stay.

The pages are for diagnosis only. The current hit rule does not use them.

## 4. Stages

### Stage 1 - Retrieval (no answer LLM, low cost)

Question: for each test question, does AI Search return a chunk that holds
the answer?

Procedure (`tests/eval/retrieval_eval.ipynb`):
1. Read `doc_intelligence.rag_eval.eval_questions` for `dataset_version`,
   filtered by `question_ids`.
2. For each question, send one HYBRID query on `index_name`
   (`WorkspaceClient().vector_search_indexes.query_index`), filter
   `{"is_latest": true}`, `num_results = fetch_k`. Return the columns
   chunk_id, doc_family, doc_version, chunk_type, pages, chunk_to_retrieve.
3. Keep `final_k` chunks. `reranker = off` keeps the first `final_k` in
   hybrid order. `reranker = llm` puts them in a new order with
   `llm_rerank()` (below).
4. **Hit rule `family_and_text` (current):** a hit is a kept chunk whose
   `doc_family` is in `doc_family` or `alt_sources`, AND whose
   `chunk_to_retrieve` holds the key value of `expected_answer` (numbers
   compared without commas and `$`; names compared without case). Pages do
   not count: a chunk has the answer or it does not, and page numbers are
   different between chunkers. Multi-doc questions need a hit from EACH
   listed family. Record the first hit rank.
   The rule `page_and_text` also needs a page in the chunk's `pages` that
   matches `page_numbers` or `alt_sources`.
5. Also record for diagnosis: `location_only_rank` (right page, no answer
   text) and `text_only_rank` (answer text, source not listed).
6. Append one row per question to `retrieval_results`: run_id, run_at (SGT),
   dataset_version, question_id, query_type ('HYBRID'), fetch_k, final_k,
   reranker, hit, first_hit_rank, hit_in_fetch_k, location_only_rank,
   text_only_rank, top_results (JSON: rank, hybrid_rank, chunk_id,
   doc_family, pages, chunk_type, score, first 300 characters),
   index_row_count, rerank_error, index_name, hit_rule.
7. Show Hit@1, Hit@3, Hit@final_k and MRR (overall, by evidence_type and by
   difficulty). Also show Hit@fetch_k. This is the ceiling: if the answer is
   not in the fetched chunks, no reranker can correct it. For each miss,
   show the top 3 kept chunks next to the expected source.

Parameters (widgets on Databricks, `EVAL_<NAME>` environment variables
locally):

| Parameter | Default | Meaning |
|---|---|---|
| index_name | `doc_intelligence.multimodal_rag.silver_chunks_index` | index to query |
| dataset_version | v2 | question set |
| hit_rule | family_and_text | `family_and_text` or `page_and_text` |
| fetch_k | 20 | chunks fetched by HYBRID search |
| final_k | 10 | chunks kept (Hit@final_k) |
| reranker | off | `off` = hybrid order; `llm` = `llm_rerank()` |
| question_ids | smoke set | comma-separated ids; `ALL` = all 34 |

Smoke set (10 questions across types and traps): Q01, Q03, Q08, Q09, Q10,
Q15, Q20, Q25, Q31, Q34. Acceptance runs use `ALL`.

How to read the results:
- text_only hit: the answer is in a place that is not listed. Add it to
  alt_sources in a new dataset version.
- location_only: right page, wrong chunk. This is a chunking or ranking
  problem.
- nothing: a real retrieval failure. Examine the chunk that must match
  (chunking, missing figure text, version confusion).

**Databricks reranker: NOT available on this workspace.** The call returns:
`BAD_REQUEST - The Reranker feature is enabled in this workspace, however a
workspace-level configuration is preventing us from accessing the reranker
model.` "Enforce Unity Gateway" is Off, so that is not the cause. The most
likely cause is a Free Edition restriction. Do NOT turn on Enforce Unity
Gateway: it disables the Databricks pay-per-token endpoints, which include
the embedding model. Reranker fine-tuning (beta) is out of scope.

**LLM reranker (our own), `reranker = llm`:**
1. HYBRID search fetches `fetch_k` (20) chunks.
2. ONE call goes to the provider service
   `system_org_catalog.external_language_models.personal-openai-gpt-5-4-mini`
   (Unity AI Gateway, OpenAI client, same authentication as silver). Input:
   the question and the chunks, each as
   `[chunk_id] (doc_family, pages, chunk_type)` + `chunk_to_retrieve`
   (maximum 4,000 characters per chunk).
3. Instruction: "Rank the chunks by how directly they contain the answer to
   the question. Prefer chunks that state the exact value. Respect the
   year/version asked for. Return JSON only: {"ranked_ids": [...]} with the
   best `final_k` chunk_ids, best first. Use only ids from the list." JSON
   response format, temperature 0.
4. Validate: remove unknown ids and duplicates. If the call fails or returns
   no valid ids, use the hybrid order (the reason goes in `rerank_error`).
5. One self-contained function, `llm_rerank(question, chunks, final_k)`, so
   that the answer agent can use it again.
Cost: one more model call per question (approximately 1-3 s). Tests showed
that the order is not repeatable at temperature 0, so it is off by default.

### Stage 2 - Answers (not built yet)

An agent answers each question. Score the answers with MLflow `Correctness`
against `expected_answer`. Report retrieval misses separately from reading
errors. Target: 90% correct or more.

## 5. Current result

Acceptance rule for the pipeline: Hit@5 >= 0.88 and MRR >= 0.70 (dataset
v2, `ALL`, reranker off, hit rule `family_and_text`).

Result of the current pipeline (dataset v2, all 34 questions,
fetch_k 20, final_k 10, reranker off):

| Hit@1 | Hit@3 | Hit@5 | Hit@10 | Hit@20 | MRR@5 | MRR@10 |
|---|---|---|---|---|---|---|
| 0.71 | 0.85 | 0.91 | 0.94 | 0.94 | 0.778 | 0.783 |

Hit@10 by evidence type: table 1.0, text 0.875, kpi_figure 1.0, chart 1.0,
infographic 1.0.

Open misses: Q07 and Q24. Both have list or multi-part answers, and their
answer chunks are not in the 20 fetched chunks.
