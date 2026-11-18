-- Bronze layer DDL. Run once per table. Safe to re-run (IF NOT EXISTS).
-- Raw file bytes are intentionally NOT stored (they stay in the source_docs volume).
--
-- File naming standard: <doc_family>_v<version>.<ext>
--   ^[a-z0-9]+(_[a-z0-9]+)*_v[1-9][0-9]*\.(pdf|docx|pptx)$
-- The regex is applied to the lowercased file name. doc_family, doc_version and doc_id
-- come from the lowercased name; doc_name keeps the original spelling.
-- Matching files go to bronze_parsed_docs; everything else goes to bronze_rejected_files.

-- Append-only: one row per ingested source file, holding the full ai_parse_document output.
-- Silver reads this table as a plain Delta stream, so rows are never updated or deleted here.
-- A re-uploaded file appends a new row with the same doc_id, so there is no primary key.
-- is_latest is computed in silver.
CREATE TABLE IF NOT EXISTS doc_intelligence.multimodal_rag.bronze_parsed_docs (
  doc_id           STRING    NOT NULL COMMENT 'sha2(<lowercased file name without extension>, 256). Not unique: a re-uploaded file appends a new row',
  doc_name         STRING    COMMENT 'Source file name',
  doc_family       STRING    COMMENT 'Part of the file name before the final _v<number>',
  doc_version      INT       COMMENT 'The <number> in _v<number>, compared as a number',
  source_path      STRING    COMMENT 'Full path of the source file in the source_docs volume',
  file_type        STRING    COMMENT 'Lowercase file extension (pdf, docx, pptx)',
  file_size_bytes  BIGINT    COMMENT 'Source file size in bytes',
  file_modified_at TIMESTAMP COMMENT 'Auto Loader modificationTime of the source file',
  image_folder     STRING    COMMENT 'page_images/<doc_family>/v<doc_version>/ folder holding rendered page images',
  parsed           VARIANT   COMMENT 'Full ai_parse_document output',
  page_count       INT       COMMENT 'Number of pages in parsed',
  has_parse_error  BOOLEAN   COMMENT 'True if parsed error_status is not empty',
  ingested_at      TIMESTAMP COMMENT 'When this row was written',
  ingested_by      STRING    COMMENT 'current_user() at ingestion time'
)
COMMENT 'Bronze: parsed source documents, append-only (one row per ingested file), written by src/notebooks/01_bronze_parse.ipynb';

-- One row per source file that failed the naming standard. These files are never parsed.
CREATE TABLE IF NOT EXISTS doc_intelligence.multimodal_rag.bronze_rejected_files (
  source_path      STRING    NOT NULL COMMENT 'Full path of the rejected file in the source_docs volume',
  doc_name         STRING    COMMENT 'Source file name',
  file_size_bytes  BIGINT    COMMENT 'Source file size in bytes',
  file_modified_at TIMESTAMP COMMENT 'Auto Loader modificationTime of the source file',
  reject_reason    STRING    COMMENT 'Why the file was rejected',
  rejected_at      TIMESTAMP COMMENT 'When this row was written',
  rejected_by      STRING    COMMENT 'current_user() at rejection time',
  CONSTRAINT bronze_rejected_files_pk PRIMARY KEY (source_path)
)
COMMENT 'Bronze: source files rejected by the naming standard, written by src/notebooks/01_bronze_parse.ipynb';
