-- Evaluation schema and dataset volume (tests/eval/EVAL_PLAN.md section 2).
-- Holds the eval question sets and, later, retrieval/answer results.
-- Run once by hand, before 02 and 03. Safe to re-run. Not used by the production job.

CREATE SCHEMA IF NOT EXISTS doc_intelligence.rag_eval
  COMMENT 'doc_rag evaluation: question sets and results (tests/eval/EVAL_PLAN.md). Not used by the pipeline job.';

CREATE VOLUME IF NOT EXISTS doc_intelligence.rag_eval.eval_datasets
  COMMENT 'Uploaded eval question sets (tests/eval/datasets/eval_questions_v<n>.csv), loaded by tests/eval/sql/03_load_eval_questions.sql.';
