-- Silver layer DDL (spec section 2, v3.2). Run once by hand. Safe to re-run (IF NOT EXISTS).
-- One row per search chunk, written by src/notebooks/02_silver_chunks.ipynb from bronze_parsed_docs.
--   text/table rows : own chunker on ai_parse_document elements   chunk_id = <doc_id>_c_<chunk_position>
--                     + LLM context sentence in chunk_to_embed
--   figure rows     : one per figure, described by a vision        chunk_id = <doc_id>_f_<element_id>
--                     model from a crop of the figure
-- The notebook's INSERT is positional: a new column must sit in the same position as in its SELECT.
-- Rows are replaced per doc_id on reprocessing, and is_latest is recomputed per doc_family.
-- Change Data Feed is on for the AI Search Delta Sync index silver_chunks_index.
-- At the v3.0 cut-over (2026-09-30) the v1 table (ai_prep_search text rows, 22 columns) was backed up to
-- silver_chunks_v1_backup (DEEP CLONE), dropped and recreated from this file. The backup was dropped in the
-- v3.1 clean-up.
-- v3.2 (2026-10-01) added figure_check and figure_check_detail to the live table with (comments as below):
--   ALTER TABLE doc_intelligence.multimodal_rag.silver_chunks ADD COLUMNS (
--     figure_check STRING COMMENT '<as below>' AFTER chunker_version,
--     figure_check_detail STRING COMMENT '<as below>' AFTER figure_check);

CREATE TABLE IF NOT EXISTS doc_intelligence.multimodal_rag.silver_chunks (
  chunk_id                STRING    NOT NULL COMMENT '<doc_id>_c_<chunk_position> (text/table) or <doc_id>_f_<element_id> (figure)',
  doc_id                  STRING    COMMENT 'From bronze: sha2(<lowercased file name without extension>, 256)',
  doc_name                STRING    COMMENT 'From bronze: original file name',
  source_path             STRING    COMMENT 'From bronze: full path in the source_docs volume',
  doc_family              STRING    COMMENT 'From bronze: lowercased part of the file name before _v<number>',
  doc_version             INT       COMMENT 'From bronze: the <number> in _v<number>, compared as a number',
  is_latest               BOOLEAN   COMMENT 'doc_version = max(doc_version) within doc_family',
  chunk_type              STRING    COMMENT 'text, table or figure',
  chunk_position          INT       COMMENT 'Text/table: 0, 1, 2 ... in reading order per doc. Figure: ai_parse_document element id',
  chunk_to_retrieve       STRING    COMMENT 'Text returned to the LLM: header + blank line + body (text/table) or model description (figure)',
  chunk_to_embed          STRING    COMMENT 'Text to embed: header + Context line + blank line + body (text/table) or built header + description (figure)',
  pages                   STRING    COMMENT 'JSON array [{page_id, image_uri}]; text/table chunks may span 2+ pages or be [], figures exactly one',
  caption                 STRING    COMMENT 'Figure only: nearest caption element on the same page',
  figure_bbox             STRING    COMMENT 'Figure only: JSON [x1, y1, x2, y2] in page image pixels',
  figure_image_uri        STRING    COMMENT 'Figure only: path of the saved PNG crop',
  figure_kind             STRING    COMMENT 'Figure only: diagram / chart / table_image / photo / map / infographic / logo_or_decorative / unknown',
  description_error       STRING    COMMENT 'Figure only: error text if the model call failed (then chunk_to_retrieve is the ai_parse_document description)',
  source_file_modified_at TIMESTAMP COMMENT 'From bronze file_modified_at',
  source_file_size_bytes  BIGINT    COMMENT 'From bronze file_size_bytes',
  bronze_ingested_at      TIMESTAMP COMMENT 'From bronze ingested_at',
  processed_at            TIMESTAMP COMMENT 'When this row was written',
  processed_by            STRING    COMMENT 'current_user() at processing time',
  section                 STRING    COMMENT 'Section heading the chunk sits under ("(continued)" stripped); NULL if none',
  element_ids             STRING    COMMENT 'JSON array of the bronze element ids in this chunk (debugging, coverage check)',
  context                 STRING    COMMENT 'Text/table only: LLM context sentence (gpt-5.4-mini); NULL if it failed',
  context_error           STRING    COMMENT 'Text/table only: error text if the context call failed',
  chunker_version         STRING    COMMENT 'v2',
  figure_check            STRING    COMMENT 'Figure only: number check of the description against the OCR text: pass / numbers_fixed / numbers_flagged / no_ocr / model_error',
  figure_check_detail     STRING    COMMENT 'Figure only: numbers not in the OCR text and OCR numbers missing from the description, or NULL',
  CONSTRAINT silver_chunks_pk PRIMARY KEY (chunk_id)
)
COMMENT 'Silver: search-ready chunks (text, table, figure) from bronze_parsed_docs, written by src/notebooks/02_silver_chunks.ipynb'
TBLPROPERTIES (delta.enableChangeDataFeed = true);
