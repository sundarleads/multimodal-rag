-- Stage 1 retrieval results (tests/eval/EVAL_PLAN.md section 4).
-- One row per question per run, appended by tests/eval/retrieval_eval.ipynb; runs are compared by run_id.
-- evidence_type / difficulty are not copied here: join eval_questions on (dataset_version, question_id).
-- Final table shape (the former 05/06 ALTER scripts are folded in; column order and comments = the live table).
-- Legacy columns top_k, location_hit, text_hit are filled only by run 1; index_name / hit_rule are NULL before
-- run D (i.e. v1 index, page rule). Run once by hand, after 01-03. Safe to re-run.

CREATE TABLE IF NOT EXISTS doc_intelligence.rag_eval.retrieval_results (
  run_id             STRING    COMMENT 'One id per notebook run (uuid4)',
  run_at             TIMESTAMP COMMENT 'When the run started (shown in SGT with session time zone Asia/Singapore)',
  dataset_version    STRING    COMMENT 'eval_questions dataset_version the question came from (e.g. v1)',
  question_id        STRING    COMMENT 'eval_questions.question_id',
  query_type         STRING    COMMENT 'Search mode: HYBRID',
  fetch_k            INT       COMMENT 'Chunks fetched by the HYBRID search (num_results)',
  final_k            INT       COMMENT 'Chunks kept after reranking (reranker off: first final_k of the hybrid order)',
  reranker           STRING    COMMENT 'off = hybrid order; llm = llm_rerank() (gpt-5.4-mini via Unity AI Gateway)',
  hit                BOOLEAN   COMMENT 'Right source AND answer key value in the same chunk, within the final_k kept (multi-doc: every source)',
  top_k              INT       COMMENT 'Legacy (run 1): num_results. New runs use fetch_k / final_k',
  location_hit       BOOLEAN   COMMENT 'Legacy (run 1): page-only hit. New runs use hit / location_only_rank',
  first_hit_rank     INT       COMMENT 'Rank (1-based, within final_k) of the first hit; multi-doc: rank at which the last source was hit. NULL on a miss. Run 1 rows: old page-only rule',
  hit_in_fetch_k     BOOLEAN   COMMENT 'Same hit rule over all fetch_k chunks in hybrid order (the ceiling for any reranker)',
  location_only_rank INT       COMMENT 'First rank (within final_k) of a chunk on an expected page WITHOUT the answer key value',
  text_only_rank     INT       COMMENT 'First rank (within final_k) of a chunk WITH the answer key value on an unlisted source',
  text_hit           BOOLEAN   COMMENT 'Legacy (run 1): answer text anywhere in the top_k. New runs use hit / text_only_rank',
  top_results        STRING    COMMENT 'JSON array of the final_k kept: rank, hybrid_rank, chunk_id, doc_family, pages (PDF page numbers = page_id + 1), chunk_type, score (hybrid), text (first 300 chars)',
  index_row_count    BIGINT    COMMENT 'indexed_row_count of index_name at run time',
  rerank_error       STRING    COMMENT 'Why llm_rerank fell back to the hybrid order (NULL = no fallback)',
  index_name         STRING    COMMENT 'AI Search index queried (A/B: silver_chunks_index = v1, silver_chunks_v2_index = v2). NULL = runs before stage 1b (v1 index)',
  hit_rule           STRING    COMMENT 'page_and_text (listed page AND answer value in one chunk, runs A-C) or family_and_text (listed doc_family AND answer value, runs D onwards). NULL = runs before stage 1b'
)
COMMENT 'doc_rag stage 1 retrieval eval results (tests/retrieval_eval.ipynb). Append-only; one row per question per run.';
