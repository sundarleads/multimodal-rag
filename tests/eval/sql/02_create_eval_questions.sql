-- Eval question table (tests/eval/EVAL_PLAN.md section 3).
-- One row per question per dataset version. CSV columns are kept as STRING, exactly as written.
-- Loaded by tests/eval/sql/03_load_eval_questions.sql. Run once by hand, after 01. Safe to re-run.

CREATE TABLE IF NOT EXISTS doc_intelligence.rag_eval.eval_questions (
  question_id     STRING    COMMENT 'Q01..Q34; unique within a dataset_version',
  question        STRING    COMMENT 'Natural-language question',
  expected_answer STRING    COMMENT 'Answer as found in the source PDF',
  doc_family      STRING    COMMENT 'doc_family holding the answer; a|b when two are needed',
  page_numbers    STRING    COMMENT 'PDF page numbers (= silver page_id + 1), comma-separated; multi-doc: family:page;family:page',
  alt_sources     STRING    COMMENT 'Other places the same answer appears, family:page;... (a hit there also counts)',
  evidence_type   STRING    COMMENT 'text / table / kpi_figure / chart / infographic',
  evidence_quote  STRING    COMMENT 'Exact words from the page',
  difficulty      STRING    COMMENT 'easy / medium / hard',
  notes           STRING    COMMENT 'Traps, version confusion, etc.',
  dataset_version STRING    COMMENT 'Question set version, from the file name eval_questions_<version>.csv (e.g. v1)',
  loaded_at       TIMESTAMP COMMENT 'When the load ran',
  loaded_by       STRING    COMMENT 'User who ran the load (current_user())'
)
COMMENT 'doc_rag eval question sets, loaded from the eval_datasets volume. Re-loading a version replaces only that version.';
