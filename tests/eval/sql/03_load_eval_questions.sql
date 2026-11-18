-- Load eval_questions_v1.csv and eval_questions_v2.csv from the eval_datasets volume into eval_questions.
-- Upload first (one per version):
--   databricks fs cp tests/eval/datasets/eval_questions_v<n>.csv \
--     dbfs:/Volumes/doc_intelligence/rag_eval/eval_datasets/eval_questions_v<n>.csv --overwrite --profile DEFAULT
-- REPLACE WHERE swaps only the rows of one dataset_version (atomic delete + insert), so re-running never
-- duplicates and other versions are untouched. One statement per version; for a new version, copy the last
-- statement and change the file name and the version literal. Published versions are never edited in place.
-- Run by hand, after 01 and 02.

SET TIME ZONE 'Asia/Singapore';

INSERT INTO doc_intelligence.rag_eval.eval_questions
REPLACE WHERE dataset_version = 'v1'
SELECT
  question_id, question, expected_answer, doc_family, page_numbers, alt_sources,
  evidence_type, evidence_quote, difficulty, notes,
  'v1'                AS dataset_version,
  current_timestamp() AS loaded_at,
  current_user()      AS loaded_by
FROM read_files(
  '/Volumes/doc_intelligence/rag_eval/eval_datasets/eval_questions_v1.csv',
  format    => 'csv',
  header    => true,
  multiLine => true,
  quote     => '"',
  escape    => '"',
  mode      => 'FAILFAST',
  schema    => 'question_id STRING, question STRING, expected_answer STRING, doc_family STRING, page_numbers STRING, alt_sources STRING, evidence_type STRING, evidence_quote STRING, difficulty STRING, notes STRING'
);

-- v2 (tests/eval/EVAL_PLAN.md 3a): v1 with Q34's fy23 pages fixed and the Q01/Q09/Q34 page checks in notes.
INSERT INTO doc_intelligence.rag_eval.eval_questions
REPLACE WHERE dataset_version = 'v2'
SELECT
  question_id, question, expected_answer, doc_family, page_numbers, alt_sources,
  evidence_type, evidence_quote, difficulty, notes,
  'v2'                AS dataset_version,
  current_timestamp() AS loaded_at,
  current_user()      AS loaded_by
FROM read_files(
  '/Volumes/doc_intelligence/rag_eval/eval_datasets/eval_questions_v2.csv',
  format    => 'csv',
  header    => true,
  multiLine => true,
  quote     => '"',
  escape    => '"',
  mode      => 'FAILFAST',
  schema    => 'question_id STRING, question STRING, expected_answer STRING, doc_family STRING, page_numbers STRING, alt_sources STRING, evidence_type STRING, evidence_quote STRING, difficulty STRING, notes STRING'
);
