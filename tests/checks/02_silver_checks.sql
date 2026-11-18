-- Silver run checks (spec 2.13). Run by hand in the SQL editor.
-- The former 02_silver_v2_checks.sql is merged in here (v3.1 clean-up). NOT part of the pipeline. Every check compares silver_chunks with bronze only, so none depends on another silver table.
SET TIME ZONE 'Asia/Singapore';

-- 1. Chunks per document and type, with is_latest
SELECT doc_name, doc_version, is_latest, chunk_type, count(*) AS chunks,
       max(processed_at) AS processed_at
FROM doc_intelligence.multimodal_rag.silver_chunks
GROUP BY ALL
ORDER BY doc_name, chunk_type;

-- 2. Body length of text/table chunks (body = chunk_to_retrieve after the header's blank line; expect max <= 2,000)
SELECT doc_name, chunk_type, count(*) AS chunks,
       min(body_len) AS min_len, percentile_cont(0.5) WITHIN GROUP (ORDER BY body_len) AS median_len,
       max(body_len) AS max_len, count_if(body_len > 2000) AS over_max, count_if(body_len < 200) AS under_min
FROM (SELECT doc_name, chunk_type,
             length(chunk_to_retrieve) - instr(chunk_to_retrieve, concat(char(10), char(10))) - 1 AS body_len
      FROM doc_intelligence.multimodal_rag.silver_chunks
      WHERE chunk_type IN ('text', 'table'))
GROUP BY ALL
ORDER BY doc_name, chunk_type;

-- 3. Coverage on text/table chunks (a figure's id is in its marker chunk AND its figure row, so figure rows are left out).
--    Expect missing = 0. An id in 2+ chunks is allowed only for a split element (long text or table): dup_other = 0.
WITH b AS (
  SELECT doc_id, doc_name, parsed
  FROM doc_intelligence.multimodal_rag.bronze_parsed_docs
  WHERE NOT has_parse_error
  QUALIFY row_number() OVER (PARTITION BY doc_id ORDER BY ingested_at DESC) = 1
),
kept AS (
  SELECT b.doc_id, b.doc_name, e.value:id::int AS element_id, e.value:type::string AS type
  FROM b, LATERAL variant_explode(b.parsed:document:elements) e
  WHERE e.value:type::string NOT IN ('page_header', 'page_footer', 'page_number', 'signature')
),
used AS (
  SELECT doc_id, element_id, count(*) AS n
  FROM doc_intelligence.multimodal_rag.silver_chunks
  LATERAL VIEW explode(from_json(element_ids, 'array<int>')) x AS element_id
  WHERE chunk_type IN ('text', 'table')
  GROUP BY ALL
),
extra AS (   -- ids in chunks that are not kept bronze elements (expect 0)
  SELECT doc_id, count(*) AS extra FROM used LEFT ANTI JOIN kept USING (doc_id, element_id) GROUP BY ALL
)
SELECT k.doc_name, count(*) AS kept_elements,
       count_if(u.n IS NULL)                                     AS missing,
       count_if(u.n > 1 AND k.type IN ('text', 'table'))         AS dup_split,
       count_if(u.n > 1 AND k.type NOT IN ('text', 'table'))     AS dup_other,
       coalesce(first(x.extra), 0)                               AS extra
FROM kept k
LEFT JOIN used u  USING (doc_id, element_id)
LEFT JOIN extra x USING (doc_id)
GROUP BY k.doc_id, k.doc_name
ORDER BY k.doc_name;

-- 4a. Context failures on text/table chunks (expect 0)
SELECT doc_name, count(*) AS chunks, count_if(context IS NULL) AS context_null,
       count_if(context_error IS NOT NULL) AS context_error
FROM doc_intelligence.multimodal_rag.silver_chunks
WHERE chunk_type IN ('text', 'table')
GROUP BY ALL
ORDER BY doc_name;

-- 4b. 10 sample contexts
SELECT doc_name, chunk_position, section, context
FROM doc_intelligence.multimodal_rag.silver_chunks
WHERE chunk_type IN ('text', 'table')
ORDER BY hash(chunk_id)
LIMIT 10;

-- 5a. Figures: found in bronze (latest ingestion per doc) = described + errors + skipped (too small or no page image).
--     Expect figure_errors = 0.
WITH b AS (
  SELECT doc_id, doc_name, parsed
  FROM doc_intelligence.multimodal_rag.bronze_parsed_docs
  WHERE NOT has_parse_error
  QUALIFY row_number() OVER (PARTITION BY doc_id ORDER BY ingested_at DESC) = 1
),
found AS (
  SELECT b.doc_id, b.doc_name, count_if(e.value:type::string = 'figure') AS figures_found
  FROM b, LATERAL variant_explode(b.parsed:document:elements) e
  GROUP BY ALL
),
rows AS (
  SELECT doc_id,
         count(*)                                   AS figure_rows,
         count_if(description_error IS NOT NULL)    AS figure_errors
  FROM doc_intelligence.multimodal_rag.silver_chunks
  WHERE chunk_type = 'figure'
  GROUP BY ALL
)
SELECT f.doc_name, f.figures_found,
       coalesce(r.figure_rows, 0) - coalesce(r.figure_errors, 0) AS described,
       coalesce(r.figure_errors, 0)                               AS figure_errors,
       f.figures_found - coalesce(r.figure_rows, 0)               AS skipped_small_or_missing
FROM found f LEFT JOIN rows r USING (doc_id)
ORDER BY f.doc_name;

-- 5b. Figure kinds
SELECT doc_name, figure_kind, count(*) AS figures
FROM doc_intelligence.multimodal_rag.silver_chunks
WHERE chunk_type = 'figure'
GROUP BY ALL
ORDER BY doc_name, figures DESC;

-- 6. is_latest per document = (doc_version = the family's max doc_version in bronze). Expect ok = true on every row.
WITH fam AS (
  SELECT doc_family, max(doc_version) AS max_version
  FROM doc_intelligence.multimodal_rag.bronze_parsed_docs
  WHERE NOT has_parse_error
  GROUP BY ALL
)
SELECT s.doc_name, s.doc_version, f.max_version,
       collect_set(s.is_latest) AS is_latest,
       collect_set(s.is_latest) = array(s.doc_version = f.max_version) AS ok
FROM doc_intelligence.multimodal_rag.silver_chunks s
JOIN fam f USING (doc_family)
GROUP BY ALL
ORDER BY s.doc_name;

-- 7. Page header/footer text inside text/table bodies (distinct header/footer lines of 10+ characters).
--    Expect 0, or only where the same words are also real body text (listed for a manual look, max 10).
WITH b AS (
  SELECT doc_id, parsed
  FROM doc_intelligence.multimodal_rag.bronze_parsed_docs
  WHERE NOT has_parse_error
  QUALIFY row_number() OVER (PARTITION BY doc_id ORDER BY ingested_at DESC) = 1
),
hf AS (
  SELECT DISTINCT b.doc_id, trim(e.value:content::string) AS line
  FROM b, LATERAL variant_explode(b.parsed:document:elements) e
  WHERE e.value:type::string IN ('page_header', 'page_footer') AND length(trim(e.value:content::string)) >= 10
)
SELECT c.doc_name, c.chunk_position, hf.line AS header_footer_text,
       left(substring(c.chunk_to_retrieve, instr(c.chunk_to_retrieve, concat(char(10), char(10))) + 2), 200) AS body_start
FROM doc_intelligence.multimodal_rag.silver_chunks c
JOIN hf ON hf.doc_id = c.doc_id
       AND instr(substring(c.chunk_to_retrieve, instr(c.chunk_to_retrieve, concat(char(10), char(10))) + 2), hf.line) > 0
WHERE c.chunk_type IN ('text', 'table')
ORDER BY c.doc_name, c.chunk_position
LIMIT 10;

-- 8. Sample figure rows
SELECT doc_name, chunk_position AS element_id, figure_kind, figure_check, section, caption, figure_image_uri,
       left(chunk_to_retrieve, 400) AS description, description_error
FROM doc_intelligence.multimodal_rag.silver_chunks
WHERE chunk_type = 'figure'
ORDER BY hash(chunk_id)
LIMIT 10;

-- 9a. figure_check per document (pass / numbers_fixed / numbers_flagged / no_ocr / model_error; expect no model_error).
--     NULL = a figure row written before v3.2.
SELECT doc_name, figure_check, count(*) AS figures
FROM doc_intelligence.multimodal_rag.silver_chunks
WHERE chunk_type = 'figure'
GROUP BY ALL
ORDER BY doc_name, figure_check;

-- 9b. Every numbers_flagged figure with its mismatches (review by hand against the crop in figure_image_uri)
SELECT doc_name, chunk_position AS element_id,
       get_json_object(pages, '$[0].page_id') + 1 AS page, figure_kind, figure_check_detail, figure_image_uri
FROM doc_intelligence.multimodal_rag.silver_chunks
WHERE chunk_type = 'figure' AND figure_check = 'numbers_flagged'
ORDER BY doc_name, element_id;

-- 10. No text/table chunk holds the OCR text (" Text: ...") of a figure that has a figure row (expect 0 rows).
--     The marker of a described figure is "[Figure: <description>]" only (spec 2.5 step 6).
WITH b AS (
  SELECT doc_id, parsed
  FROM doc_intelligence.multimodal_rag.bronze_parsed_docs
  WHERE NOT has_parse_error
  QUALIFY row_number() OVER (PARTITION BY doc_id ORDER BY ingested_at DESC) = 1
),
described AS (   -- figures with a figure row, with their marker's " Text: <OCR>" as the chunker would write it
  SELECT f.doc_id, f.doc_name, f.chunk_position AS element_id,
         regexp_replace(trim(e.value:content::string), '\\s+', ' ') AS ocr
  FROM doc_intelligence.multimodal_rag.silver_chunks f
  JOIN b ON b.doc_id = f.doc_id,
  LATERAL variant_explode(b.parsed:document:elements) e
  WHERE f.chunk_type = 'figure' AND e.value:id::int = f.chunk_position
    AND length(trim(e.value:content::string)) > 0
)
SELECT d.doc_name, d.element_id, c.chunk_position, left(d.ocr, 40) AS ocr_start
FROM described d
JOIN doc_intelligence.multimodal_rag.silver_chunks c
  ON c.doc_id = d.doc_id
 AND c.chunk_type IN ('text', 'table')
 AND array_contains(from_json(c.element_ids, 'array<int>'), d.element_id)
 -- a short OCR text must match up to the marker's "]", so "1" does not match another figure's "Text: 18,450"
 AND instr(c.chunk_to_retrieve,
           CASE WHEN length(d.ocr) <= 40 THEN concat(' Text: ', d.ocr, ']')
                ELSE concat(' Text: ', left(d.ocr, 40)) END) > 0
ORDER BY d.doc_name, d.element_id;
