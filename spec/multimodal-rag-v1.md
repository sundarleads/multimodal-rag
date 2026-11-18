# Multimodal RAG on DABs - pipeline specification (version 1)

Multimodal document RAG pipeline on Databricks (Free Edition, serverless).
Bundle: `doc_rag`, target `prod`, profile `DEFAULT`.
Schema: `doc_intelligence.multimodal_rag`.

This file describes the current design. The evaluation method and the
current results are in `tests/eval/EVAL_PLAN.md`. Cost tracking is in
`spec/cost-tracking-v1.md`.

| Layer  | Notebook | Object(s) |
|--------|----------|-----------|
| Bronze | `src/notebooks/01_bronze_parse.ipynb` | `bronze_parsed_docs`, `bronze_rejected_files` |
| Silver | `src/notebooks/02_silver_chunks.ipynb` | `silver_chunks` |
| Index  | `src/endpoints/ai_search/` + `src/notebooks/03_silver_chunks_index_sync.ipynb` | `silver_chunks_index` on `hcsa_search_endpoint` |

Job `doc_rag_pipeline` (`resources/doc_rag_job.yml`, manual trigger):
`bronze_parse` -> `silver_chunks` -> `silver_chunks_index_sync`.

---

## 0. Shared rules (all layers)

- Timezone: `spark.sql.session.timeZone = Asia/Singapore`. All timestamps in SGT.
- Notebooks run both locally (Databricks Connect) and in jobs. First cell reuses
  `spark` if defined, else `DatabricksSession.builder.profile("DEFAULT").serverless(True)`.
  Use `.show()`, not `display()`.
- All bundle commands: `-t prod --profile DEFAULT`.
- **Pipeline notebooks contain pipeline logic only.** No verification,
  reporting or "show me the result" cells (no `SELECT ... GROUP BY` summaries,
  no sample-row prints, no row counts). Those run on every scheduled job,
  cost compute and time, and nobody reads them in production.
- Folder layout, numbering (`NN_` = layer number: 01 bronze, 02 silver,
  03 index), naming and the notebook/SQL coding standard: `docs/conventions.md`.
  Notebooks in `src/notebooks/`, DDL in `src/sql/`.
- Everything run by hand lives in `tests/`: run checks in `tests/checks/`,
  retrieval evaluation in `tests/eval/`, unit tests in `tests/unit/`. Checks
  run in the SQL editor or via `databricks experimental aitools tools query`.
  Cost analysis lives in `cost/notebooks/` (`spec/cost-tracking-v1.md`).
- Deployment: `spec/`, `tests/` and `cost/` ARE deployed with the bundle so
  they can be read and run in the workspace, but no job may run anything in
  `tests/` or `cost/`. Only `src/endpoints/` is excluded from bundle sync
  (one-time configs, run locally).
- Errors must fail loudly: raise an exception on a real failure (e.g. every
  model call in a micro-batch failed); do not print-and-continue.
- Volumes:
  - `source_docs` - input files
  - `page_images` - rendered pages `<doc_family>/v<doc_version>/<hash>.jpg`,
    figure crops `<doc_family>/v<doc_version>/figures/`
  - `checkpoints` - streaming state, one sub-folder per table
- `doc_version` is an INT. Always compare versions as numbers.

### Naming standard (enforced in bronze)

Pattern: `<doc_family>_v<version>.<ext>`
Regex (applied to the LOWERCASED file name):
`^[a-z0-9]+(_[a-z0-9]+)*_v[1-9][0-9]*\.(pdf|docx|pptx)$`

- Case-insensitive: `AGENCY_X_V2.pdf` and `agency_x_v2.pdf` are the same document.
- Spaces, hyphens and a missing `_v<number>` are rejected.

---

## 1. Bronze layer

**Job task:** `bronze_parse`.

**Input:** Auto Loader (`binaryFile`, no glob filter, `availableNow`) over
`source_docs`, checkpoint `checkpoints/bronze_parsed_docs/`.

**Per batch (`foreachBatch`):**
1. Check each file name against the naming standard.
2. Non-matching -> MERGE into `bronze_rejected_files` on `source_path`. Not parsed.
3. Matching -> `ai_parse_document(content, map('version','2.0',
   'imageOutputPath', <literal folder>, 'descriptionElementTypes','*'))`,
   one call per file (`imageOutputPath` must be a literal).
4. APPEND to `bronze_parsed_docs` with `INSERT INTO ... BY NAME`.

DDL: `src/sql/01_create_bronze_tables.sql`.

**`bronze_parsed_docs` (append-only, one row per file per ingestion):**

| Column | Type | Notes |
|---|---|---|
| doc_id | STRING NOT NULL | sha2(lowercased file name without extension, 256). Not unique |
| doc_name | STRING | original file name, original case |
| source_path | STRING | |
| doc_family | STRING | lowercased, part before `_v<n>` |
| doc_version | INT | |
| file_type | STRING | pdf / docx / pptx |
| file_size_bytes | BIGINT | |
| file_modified_at | TIMESTAMP | |
| image_folder | STRING | `/Volumes/.../page_images/<doc_family>/v<doc_version>/` |
| parsed | VARIANT | full ai_parse_document output |
| page_count | INT | |
| has_parse_error | BOOLEAN | |
| ingested_at | TIMESTAMP | |
| ingested_by | STRING | current_user() |

**`bronze_rejected_files`:** source_path, doc_name, file_size_bytes,
file_modified_at, reject_reason, rejected_at, rejected_by. MERGE on source_path.

**Bronze facts silver must respect:**
- Bronze is APPEND-ONLY. Never MERGE, UPDATE, DELETE or ALTER it.
  (Silver streams it; any non-append change breaks the stream.)
- Serverless retries a failed task, and appends are not idempotent, so
  duplicate rows for the same `doc_id` can appear.
- `is_latest` is NOT in bronze. Silver computes it.
- On success `parsed:error_status` is a JSON null, not SQL NULL. Detect
  errors with `coalesce(size(try_variant_get(parsed,'$.error_status','ARRAY<VARIANT>')),0) > 0`.
- Page images are `<hash>.jpg`. Take paths from
  `parsed:document:pages[*].image_uri`; never build file names.
- Paths may come back with a `dbfs:` prefix. Normalise by stripping it.
- Auto Loader does not reprocess a re-uploaded file with the same name
  (`cloudFiles.allowOverwrites` off). A new version is a new `_v<n+1>` file.

### ai_parse_document output (v2.0) - shape used by silver

```
document.pages[]    : { id (0-based), image_uri }
document.elements[] : { id, type, content, description, confidence,
                        bbox: [ { page_id, coord: [x1, y1, x2, y2] } ] }
error_status        : [...]
metadata            : { id, version }
```
- ALL elements sit in ONE flat `elements` list. Each points to its page via
  `bbox[0].page_id`. `bbox.coord` is in pixels on the rendered page image.
- Element ids are 0..n-1 without gaps, equal to the array position, and id
  order is reading order: pages never go back, and every jump up on the same
  page goes to the next column on the right (checked on the 5 sample
  documents, 2,315 elements).
- Types found: text, section_header, table, page_number, page_footer,
  page_header, figure, title, footnote, caption, signature. No list-item type.
- Figures: `content` is the text read from the image (often empty);
  `description` is a short AI summary.
- Tables: `content` is HTML.

---

## 2. Silver layer

### 2.1 Design

Turn each bronze document into search-ready chunk rows in one table,
`silver_chunks`:
- **text and table rows** built by our own chunker from the
  `ai_parse_document` elements: small, cut at element boundaries, never
  across sections, with a fixed header and one LLM context sentence per chunk
  (contextual retrieval);
- **figure rows**, one per figure, with a meaning-focused description written
  by a vision model from a crop of that figure plus its page context.

```
bronze.parsed
   |-- elements -> chunker (workers, no LLM)          -> text/table chunks
   |                                                          |
   '-- figures  -> size filter -> crop                        |
                          |                                   |
                 one LLM stage (driver thread pool, gpt-5.4-mini):
                   figure descriptions + context sentences
                          |
                 final columns -> silver_chunks (replace per doc_id)
```

**Standard for all document types.** Nothing may depend on this dataset: no
year/FY fields, no report-specific rules, no filters beyond the generic ones
(`doc_family`, `doc_version`, `is_latest`, `chunk_type`).

### 2.2 Model (mandatory)

All model calls (figure descriptions and context sentences) go to the Unity
AI Gateway model provider service, from Python:
- OpenAI Python client
- `base_url = https://<workspace-host>/ai-gateway/openai/v1`
- `default_headers = {"Databricks-Model-Provider-Service":
  "system_org_catalog.external_language_models.personal-openai-gpt-5-4-mini"}`
- `model = "gpt-5.4-mini"` (from `databricks ai-gateway
  get-model-provider-service`; `/models` returns 404)
- `api_key` = a Databricks token fetched at RUNTIME via the Databricks SDK
  (`WorkspaceClient().config.authenticate()`; works locally with profile
  DEFAULT and inside the job). Never hardcode, log or print it. It reaches
  `foreachBatch` only through the `make_process_batch(...)` closure.
- One client, one request timeout, one retry policy: HTTP 429, 5xx and
  timeouts, backoff 2 s, 4 s, 8 s.

Do NOT use `ai_query`: it does not support provider services, and with
`files =>` on an external serving endpoint it fails (no `image_input`
capability). Do NOT use the `openai-byok` serving endpoint
(`src/endpoints/serving/`, reference only).

### 2.3 Table `silver_chunks`

DDL: `src/sql/02_create_silver_chunks.sql` (run once by hand). Change Data
Feed ENABLED (needed for the Delta Sync index). One row per chunk, 29
columns, primary key `chunk_id` (informational).

| Column | Type | Text / table rows | Figure rows |
|---|---|---|---|
| chunk_id | STRING NOT NULL | `<doc_id>_c_<chunk_position>` | `<doc_id>_f_<element_id>` |
| doc_id, doc_name, source_path | STRING | from bronze | from bronze |
| doc_family | STRING | from bronze | from bronze |
| doc_version | INT | from bronze | from bronze |
| is_latest | BOOLEAN | computed (2.10) | computed (2.10) |
| chunk_type | STRING | `text` or `table` | `figure` |
| chunk_position | INT | 0, 1, 2 ... in reading order per document | element id |
| chunk_to_retrieve | STRING | header + blank line + body (2.9) | model description |
| chunk_to_embed | STRING | header + Context line + blank line + body (2.9) | built (2.9) |
| pages | STRING | JSON `[{page_id, image_uri}]`, may span 2+ pages or be `[]` | exactly one page |
| caption | STRING | NULL | nearest caption |
| figure_bbox | STRING | NULL | JSON coord |
| figure_image_uri | STRING | NULL | path of the saved crop |
| figure_kind | STRING | NULL | diagram / chart / table_image / photo / map / infographic / logo_or_decorative / unknown |
| description_error | STRING | NULL | error if the model call failed |
| source_file_modified_at | TIMESTAMP | from bronze file_modified_at | same |
| source_file_size_bytes | BIGINT | from bronze file_size_bytes | same |
| bronze_ingested_at | TIMESTAMP | from bronze ingested_at | same |
| processed_at | TIMESTAMP | now | now |
| processed_by | STRING | current_user() | current_user() |
| section | STRING | section the chunk sits under; NULL if none | section from the page context |
| element_ids | STRING | JSON array of bronze element ids in the chunk | `[<element_id>]` |
| context | STRING | LLM context sentence; NULL if it failed | NULL |
| context_error | STRING | error if the context call failed | NULL |
| chunker_version | STRING | `v2` | `v2` |
| figure_check | STRING | NULL | `pass` / `numbers_fixed` / `numbers_flagged` / `no_ocr` / `model_error` (2.7d) |
| figure_check_detail | STRING | NULL | mismatched numbers, or NULL |

The write is positional (`INSERT ... REPLACE WHERE`): a new column must be
added to the table at the same position as in the notebook's SELECT
(`ADD COLUMN ... AFTER ...`), and the DDL file updated to match.

### 2.4 Incremental read

Plain Delta stream on bronze (append-only, so no Change Data Feed needed):
```
spark.readStream.table("doc_intelligence.multimodal_rag.bronze_parsed_docs")
  trigger(availableNow=True)
  checkpoint: /Volumes/doc_intelligence/multimodal_rag/checkpoints/silver_chunks/
```
Inside `foreachBatch` (use `batch_df.sparkSession`, not outer `spark`):
1. Drop rows with `has_parse_error = true`.
2. Dedupe: keep the newest `ingested_at` per `doc_id`.
3. SKIP (no model cost) any `doc_id` already in `silver_chunks` with the same
   `source_file_modified_at` AND `source_file_size_bytes` (retry duplicates).
4. Process the rest (2.5-2.9), write (2.10).

### 2.5 Chunker (pure Python, runs on the workers)

`groupBy("doc_id").applyInPandas(...)` with `to_json(parsed)` as input, one
document per group. No LLM, no token, no network.

**Mandatory: the chunker runs on the workers, never on the driver.** It must
scale with the number of documents. A driver fallback is not allowed, even
if it is faster at today's size.
- All the logic is in one pure function,
  `chunk_document(parsed_json, target_chars, max_chars, min_chars) -> list of
  chunks` (it also builds the `pages` and `element_ids` JSON). `make_chunker`
  is only the pandas wrapper.
- Python UDFs (incl. `applyInPandas`) fail from local Databricks Connect in
  this workspace (sandbox "exec format error"). That is a LOCAL limit only:
  test `chunk_document` locally as plain Python on bronze JSON, and the
  `applyInPandas` path on Databricks (`debug_doc_name`, 2.11).
- If `applyInPandas` fails on serverless in the job, STOP and report. Do not
  fall back to the driver.

Rules:
1. **Read elements** in id order (= reading order, section 1).
2. **Drop** `page_header`, `page_footer`, `page_number` and `signature`
   (handwriting OCR, garbled; the printed name and role under a signature
   are `caption` elements and are kept).
3. **No document title from elements.** The first `title` element is not a
   usable document title (e.g. "GOVERNMENT GAZETTE" for all financial
   statements); the header names the document by `doc_name` only (2.6).
4. **Section tracking:** a `section_header` or `title` sets the current
   section. A new section always starts a new chunk; the heading text is the
   chunk's first line.
   - **Stacked headings:** headings with no body in between (e.g. a running
     title "AGENCY A AND ITS SUBSIDIARIES" followed by
     "BALANCE SHEETS AS AT 31 MARCH 2024") all become first lines of the next
     chunk; `section` = the last heading. An empty section makes no chunk.
   - **"(continued)":** "(continued)" (case-insensitive, anywhere in the
     heading) is stripped from the section name, and so are inline tags such
     as `<u>` or `<s>` (the chunk body keeps the source text). A heading stack
     whose last stripped name equals the current section continues that
     section: no new chunk, the heading lines are not repeated, and their
     element ids are still recorded in `element_ids`. (Decided on the stack,
     not per heading, so a running title between two "(continued)" headings
     does not reset the section on every page.)
   - **Running titles:** a heading whose stripped name (case-insensitive) is
     found on 3 or more pages (`RUNNING_TITLE_PAGES`) sets the section only at
     its first occurrence. Later occurrences add no line and no name; their
     ids are still recorded.
5. **Text** (`text`, `caption`, footnotes and other body types): add elements
   to the current chunk while the body stays <= `target_chars` (1,200). Never
   exceed `max_chars` (2,000). Chunks may cross pages, never sections. One
   element longer than `max_chars`: split at sentence ends; a sentence still
   too long: split at the last space before `max_chars`.
6. **Figures inside text:** add the figure in place.
   - Figure that gets a figure row (passes the size filter, 2.7a):
     `[Figure: <description>]` only. Its image text is NOT copied here: it is
     one flat line in the wrong order (e.g. an org chart's names and titles
     run together) and misleads the answer model. The figure row holds the
     structured version.
   - Figure skipped as too small: `[Figure: <description> Text: <content>]`
     (keeps small KPI tiles, such as one number with a label, searchable).
     Leave out ` Text: <content>` when the content is empty.
   The chunker therefore needs the same size rule as 2.7a (one shared
   function `is_described_figure(element, page)`).
7. **Tables:** always their own chunk (`chunk_type = 'table'`). Convert the
   HTML to a markdown pipe table with Python's standard `html.parser` (no
   lxml on the workers). Merged cells: keep the text in the first cell. Keep
   the nearest caption above the table. A table longer than `max_chars`:
   split by rows and repeat the header in every piece. The header is the
   first row plus all further leading rows made only of `<th>` cells
   (financial statements have two: "Group / Agency A" and the dates).
8. **Tiny chunks:** a text chunk under `min_chars` (200) is merged BACKWARD
   into the previous chunk of the same section (text or table, e.g. a
   footnote under a table) if the result stays <= `max_chars`. Otherwise it
   stays as it is. Table chunks are not merged.
9. No overlap between chunks (the header and context carry the link).
10. For each chunk keep: body, section, pages (from the elements' `bbox` page
    ids, with `image_uri` from `document.pages`), element_ids. An element
    split over several chunks has its id in every piece. Headings left over
    at the end of the document go to the last chunk.

### 2.6 Header (fixed, no LLM)

```
Document: <doc_name>
Section: <section>          (line left out if NULL)
Pages: <first>-<last>       (PDF page = page_id + 1; one number for a single
                             page, e.g. "Pages: 25"; line left out if no pages)
```

### 2.7 Figures

**a) Find figures.** `variant_explode(parsed:document:elements)`, keep
`type = 'figure'`.
- `page_id` = `bbox[0].page_id`; page image = `parsed:document:pages` where
  `id = page_id` (strip `dbfs:`)
- `caption` = the `caption` element on the same page closest by element id;
  NULL if none
- skip figures whose bbox area < `min_figure_area_pct` of the page image area
  (icons, logos, QR codes, small KPI tiles). Nothing is lost: their short
  description and image text are in the text chunks (2.5 step 6).
- every other figure is described (no cap by default); `max_figures` > 0 only
  limits a manual debug run, applied per micro-batch before any model call

**b) `build_page_context(figure_id, page_els) -> (section, page_context)`**
from the SAME page's elements: the nearest `title` and `section_header` (the
last one before the figure, else the first one after it), then the page's
`text` and `caption` content in element order, cut to ~1,500 characters. This
tells the model WHY the figure is there (e.g. a photo on the "Message from
the CEO" page).

**c) `image_processor(page_image_path, bbox, caption, page_context, ocr_text, *,
doc_name, crop_path, fallback_description) -> (description, figure_kind,
crop_path, figure_check, figure_check_detail, error)`**
`ocr_text` = the figure element's `content` from `ai_parse_document` (exact
spelling, unreliable order).
1. Open the page image; crop by bbox coord, pad 20 px, clip to page edges.
2. Save the crop as PNG to `<image_folder>figures/<doc_id>_f_<element_id>.png`
   (overwritten by name on a rerun).
3. Send the crop (base64 data URI) + document name + caption +
   page_context + ocr_text, ONE figure per request, with the prompt below.
   **Dense figure:** if `ocr_text` is longer than `dense_ocr_chars` (600),
   send in the SAME request the full crop PLUS 4 tiles (2 x 2, 15% overlap,
   full resolution) and add to the prompt: "Image 1 is the whole figure;
   images 2-5 are zoomed quarters - use them to read small text." One call,
   no merging.
3b. Run the number check (2.7d). On failure retry ONCE with the same
   images plus: "Your answer has numbers not in the OCR text: <list>. These
   OCR numbers are missing: <list>. Look at the image again and correct
   only what is wrong. Return the full answer again in the same structure."
   Check again. If both answers fail, keep the answer with fewer invented
   numbers (then fewer missing numbers; the retry wins a tie).
4. Parse `FIGURE_KIND` from the answer into `figure_kind`; anything
   unrecognised becomes `unknown`.
5. On final failure: return `ai_parse_document`'s own figure `description`,
   `figure_kind = 'unknown'`, and the error text.

**d) Number check (code, no LLM).** Numbers matter most: a wrong number is
worse than a missing one.
- Normalise: remove `,` `$` `%` and spaces inside numbers; compare as
  strings (`8,275` = `8275`; `1.9` stays `1.9`).
- Count a number if it has 2+ digits, a decimal point, `%` or `$`. Ignore
  unit ids: the `<id>.` at the start of a UNITS or VISIBLE TEXT line (the
  model numbers VISIBLE TEXT per unit too), `under: <id>`, and in RELATIONS
  the id before `->` and EVERY id of the list after it (`22/23/24/25`,
  `8,10,12,14`, `8, 10 and 12`). Numbers in a relation's label (e.g.
  `port 443`) are still counted.
- Unit tests: `tests/unit/test_02_silver_number_check.py` (run by hand:
  `python3 -m unittest discover -s tests/unit -v`).
- Check A (no invented numbers): every counted number in UNITS, RELATIONS
  and VISIBLE TEXT must appear in `ocr_text`, `page_context` or the caption.
- Check B (no dropped numbers): every counted number in `ocr_text` must
  appear in the answer.
- `figure_check` = `pass` | `numbers_fixed` (passed after the retry) |
  `numbers_flagged` (still failing; `figure_check_detail` lists the
  mismatches) | `no_ocr` (empty `ocr_text`, check not possible, e.g. photos)
  | `model_error` (call failed, fallback description used).
- A flagged figure is still written (never silently dropped) and is reviewed
  by hand (2.13 check 9).

Volume files are read and written through the Files API
(`WorkspaceClient.files.download/upload`), not `/Volumes` paths, so the code
does not depend on a FUSE mount in the server-side worker.

Prompt (user message; fill the placeholders). One generic prompt for every
figure type; no per-type prompts.
```
You are turning one figure from the document "<doc_name>" into text so that
people can FIND it and ANSWER questions from it.

Inputs:
- the figure image (and, for dense figures, zoomed quarters)
- context from the same page: <page_context>
- caption: <caption or "none">
- OCR text of the figure (spelling is exact, but the ORDER may be wrong):
  <ocr_text or "none">

Rules:
- Use the image for layout and connections. Use the OCR text to spell names
  and copy numbers EXACTLY. Never change, round or invent a number.
- Keep every label with the thing it belongs to. Never write a flat run of
  text.
- State only what the image or the context shows. Unreadable: [unreadable].
  Unsure: add [?].
- If the figure has several parts (e.g. a chart inside a flowchart),
  describe each part separately.

Write plain text in exactly this structure:

FIGURE_KIND: one of diagram | chart | table_image | photo | map | infographic | logo_or_decorative

SUMMARY: 2-3 sentences. What the figure shows and why it is in this
document. Name people, places, projects or systems only when the figure or
the context identifies them.

LIKELY QUESTIONS: 3-5 short questions a reader could ask that this figure
answers. Write the questions themselves, never this instruction.

PART <n>: <title>        (repeat for each part; most figures have one)
STRUCTURE: one of hierarchy | flow_sequence | cycle | levels | network |
  matrix | data_chart | timeline | map_photo | other
UNITS: one line per box, label or value: "<id>. <label> | <details>"
  - hierarchy: "<id>. <name> | <role/title> | under: <parent>"
  - flow_sequence: steps, decisions, start/end; sequence diagrams: actors,
    then messages in order
  - cycle: stages in order
  - levels (pyramid, funnel, layers): level 1 = top
  - network: components and boundaries/zones
  - matrix / table: "<row> x <column> = <cell>"
  - data_chart: title, axes with units, every series and EVERY value with
    its label and period
  - timeline: "<date> | <event>" in order
  - map_photo: what it shows, labelled places, names only if stated
  - other: whatever units the figure has
RELATIONS: one line per link: "<from id> -> <to id> (arrow/line type,
  label or condition)". Cycle: say which stage links back. "none" if none.
ORDER: how to read it (top-down, left-right, clockwise from X, step order)
  or "n/a".

VISIBLE TEXT: all text in the figure, grouped per unit, one unit per line,
copied exactly. "none" if there is none.

CHECK: units you could not read or are unsure of, or "none".

For logo_or_decorative write only FIGURE_KIND and one SUMMARY line.
```

### 2.8 Context sentence (LLM)

- Batch: up to `context_batch_size` (10) chunks of ONE document per call.
- JSON response format, temperature 0.
- Validate: every chunk_position in the batch has a non-empty context of at
  most 60 words. Missing or invalid: ask that batch once more (valid answers
  from the first try are kept), then set `context = NULL` and `context_error`
  for the rest.

Prompt (user message; fill the placeholders):
```
You write short context sentences that help a search engine find chunks
of a document.

Document name: <doc_name>
Start of the document (first 2,000 characters of chunk bodies):
<opening>
Sections in order:
<section list, max 3,000 characters>

For EACH chunk below, write ONE sentence (max 50 words) that says what the
chunk is about and where it sits in this document. Name the subject,
people, organisations, dates or periods ONLY when the chunk or the document
text above states them. Do not repeat the chunk. Do not guess. Do not add
facts.

Chunks:
[<chunk_position>] Section: <section>
<body, max 2,500 characters>
...

Return JSON only:
{"contexts": [{"position": <chunk_position>, "context": "<sentence>"}]}
with one entry for every chunk above.
```

### 2.9 Final columns

Text and table rows:
- `chunk_to_retrieve` = header + blank line + body (source text only; no LLM
  text goes to the answer model)
- `chunk_to_embed` = header + `Context: <context>` (line left out if NULL)
  + blank line + body

Figure rows:
- `chunk_to_retrieve` = model output
- `chunk_to_embed` =
```
Document: <doc_name>
Version: <doc_version>
Section: <section from page_context>
Caption: <caption>
Page Number: <page_id + 1>
Figure kind: <figure_kind>
Figure description (AI-generated from the image and page context): <model output>
```

### 2.10 Micro-batch flow and write

`02_silver_chunks.ipynb` does, per micro-batch:
1. **Chunker on the workers** (2.5), chunks collected to the driver.
2. **Figure candidates** (2.7a), size-filtered.
3. **One LLM stage on the driver:** a single thread pool (`llm_parallelism`,
   8) runs every model call of the micro-batch: figure descriptions first
   (the slower calls), then the context batches. The work is I/O-bound and
   the token stays in one place.
4. **Fail loudly:** if EVERY model call in the micro-batch fails, raise
   before writing, so the checkpoint does not advance. A single failed call
   only sets `description_error` (figure) or `context = NULL` +
   `context_error` (text/table).
5. **Write:** `INSERT INTO silver_chunks REPLACE WHERE doc_id IN (...)`
   (atomic delete + insert per document, so reruns never duplicate).
6. **`is_latest`:** a MERGE sets `is_latest = (doc_version = max(doc_version)
   in the family)` for every `doc_family` touched, comparing as numbers and
   updating only rows that change. Never use upload order.

### 2.11 Notebook parameters

Job `base_parameters` or widgets; the job passes the defaults.

| Parameter | Default | Meaning |
|---|---|---|
| target_chars | 1200 | fill text chunks up to this body length |
| max_chars | 2000 | hard cap on a body (text and table pieces) |
| min_chars | 200 | smaller text chunks merge backward (2.5 step 8) |
| context_batch_size | 10 | chunks per context call |
| llm_parallelism | 8 | thread pool for all model calls |
| max_figures | 0 | 0 = NO cap (production). A positive value only for a manual debug run; never commit it |
| min_figure_area_pct | 2 | skip smaller figures (2.7a) |
| dense_ocr_chars | 600 | OCR text longer than this = dense figure: send 4 zoomed tiles too (2.7c) |
| debug_doc_name | "" | empty = normal stream. A `doc_name` processes that one bronze document as a batch read, without the stream or its checkpoint; never commit it non-empty |

Debug run on one document:
```
databricks bundle run doc_rag_pipeline -t prod --profile DEFAULT \
  --only silver_chunks --notebook-params debug_doc_name=<doc_name>
```
It skips documents already in silver (2.4 step 3), so delete that document's
rows first (2.14 reset).

### 2.12 Libraries and job

- `%pip install openai pillow` (pinned; same pins in `requirements.txt`). On
  Databricks the notebook's `%pip` environment is shared with the server-side
  `foreachBatch` worker. Locally the session is built with
  `DatabricksEnv().withDependencies(...)` instead.
- Task `silver_chunks` in `resources/doc_rag_job.yml`, `depends_on:
  bronze_parse`, serverless (no cluster block), `base_parameters` as 2.11.

### 2.13 Checks (`tests/checks/02_silver_checks.sql`, by hand)

1. Chunks per doc_name and chunk_type, with `is_latest`.
2. Body length of text/table chunks: min, median, max (expect max <= 2,000),
   counts over max and under min.
3. Coverage on text/table chunks: every non-dropped bronze element id appears
   in at least one chunk's `element_ids` (expect 0 missing). An id in more
   than one chunk is allowed only for an element split over several chunks.
   (Figure rows are left out: a figure's id is in its marker chunk AND its
   figure row.)
4. `context IS NULL` count (expect 0) and 10 sample contexts.
5. Figures per document: found in bronze = described + errors + skipped as
   too small (expect 0 errors); figure_kind counts.
6. `is_latest` per doc_name = (doc_version = the family's max version in
   bronze).
7. No chunk body contains page header/footer text (expect 0, or only where
   the same words are real body text).
8. 10 sample figure rows.
9. `figure_check` counts per document, and every `numbers_flagged` row with
   its `figure_check_detail` (review by hand).
10. No text/table chunk contains ` Text: ` for a figure that has a figure
   row (2.5 step 6).

### 2.14 Facts, reset and known limits

- `foreachBatch` runs server-side: its prints never reach the notebook.
- Local streaming `foreachBatch` fails (sandbox exec format error). Test the
  batch logic on Databricks with `debug_doc_name`.
- `numInputRows` in `query.recentProgress` can be `None` on serverless.
- **Reset** (after a prompt or chunker change): silver skips documents it
  already processed, so reset ONLY silver: `DELETE FROM silver_chunks` (all
  rows or the affected `doc_id`s; keeps the table and CDF), then
  `databricks fs rm -r dbfs:/Volumes/doc_intelligence/multimodal_rag/checkpoints/silver_chunks --profile DEFAULT`,
  then rerun. A debug run only needs the DELETE for its document. Never touch
  bronze or its checkpoint.

**Known limits:**
- `page_context` stops at 1,500 characters. On text-heavy pages, captions or
  names late on the page can be cut off.
- Artist's impressions are classed as `photo`.
- The chunker strips inline tags such as `<s>` from section names. The figure
  page context does not, so a figure row can show a section such as
  `<s>2021</s>`.
- List and multi-part answers are not always retrieved
  (`tests/eval/EVAL_PLAN.md`, section 5).
- Stored rows keep the output of the code that wrote them. After a prompt or
  chunker change, reset silver and run it again (see **Reset** above).

---

## 3. AI Search index

AI Search = the renamed Vector Search. CLI/SDK names are still
`vector-search-*`.

### 3.1 Design

```
source_docs -> bronze (task 1) -> silver (task 2) -> index sync (task 3)
                                                         |
   endpoint + index: created ONCE by hand from src/endpoints/ai_search/
```
- **Endpoint** (compute): `hcsa_search_endpoint`, type STANDARD, SHARED with
  other projects (it also hosts their indexes). Free Edition allows ONE
  endpoint. Never create, modify or delete it or any other index on it.
- **Index** (data): `silver_chunks_index`, hosted on that endpoint.

### 3.2 Index definition

| Setting | Value |
|---|---|
| Index name | `doc_intelligence.multimodal_rag.silver_chunks_index` |
| Endpoint | `hcsa_search_endpoint` |
| Type | DELTA_SYNC, managed embeddings |
| Source table | `doc_intelligence.multimodal_rag.silver_chunks` (CDF on) |
| Primary key | `chunk_id` |
| Embedding source column | `chunk_to_embed` |
| Embedding model | `databricks-gte-large-en` (8,192-token context; `bge` is only 512 and would cut long figure descriptions) |
| Pipeline type | TRIGGERED |
| columns_to_sync | chunk_id, doc_id, doc_name, doc_family, doc_version, is_latest, chunk_type, chunk_position, chunk_to_retrieve, chunk_to_embed, pages, caption, figure_kind, figure_image_uri, section, context |

Notes:
- Only synced columns can be returned or filtered on at query time.
- Queries use `query_type = "HYBRID"` (keyword + similarity; the keyword side
  uses the text columns, no extra setup).
- Standard endpoint filters use dictionary format, e.g.
  `{"is_latest": true}`, `{"doc_family": "agency_annual_report_fy23"}`.
- Embeddings use a Databricks-hosted model, so they count against Free
  Edition limits.
- The Databricks reranker is blocked on this workspace (Free Edition); see
  `tests/eval/EVAL_PLAN.md`.

### 3.3 One-time setup: `src/endpoints/`

```
src/endpoints/
  README.md                        what each object is + CLI commands
  ai_search/
    hcsa_search_endpoint.json      endpoint config (exists, shared - never delete)
    silver_chunks_index.json       index config (3.2), CLI --json format
    create.sh                      idempotent: endpoint if missing, index if missing, then status
  serving/
    openai_byok_endpoint.json      legacy external endpoint (reference only, unused)
    create.sh
```
- One JSON per object, in the format the CLI takes with `--json @file`.
- No secrets in these files, only secret references.
- Run from the project root: `sh src/endpoints/ai_search/create.sh`.
- To change the index definition: edit `silver_chunks_index.json`, run
  `delete-index` on THIS index only, then run `create.sh` again.

### 3.4 Refresh: job task 3 `silver_chunks_index_sync`

- `task_key: silver_chunks_index_sync`, `depends_on: silver_chunks`,
  `notebook_task: ../src/notebooks/03_silver_chunks_index_sync.ipynb`, serverless.
- The notebook calls
  `WorkspaceClient().vector_search_indexes.sync_index(index_name=...)`. It
  only TRIGGERS the sync and returns; the index re-embeds changed rows (via
  silver's Change Data Feed) in the background, so it can lag a few minutes.
- A sync that is already running counts as success.
- A missing index FAILS with "run src/endpoints/ai_search/create.sh first".
- Widget `index_name` (default `...silver_chunks_index`); the job passes
  nothing. No Spark, no verification code (rule 0).

### 3.5 Checks (`tests/checks/03_index_checks.md`, by hand)

- `databricks vector-search-indexes get-index <index> --profile DEFAULT`:
  status READY, indexed row count = `SELECT count(*) FROM silver_chunks`.
- 3 test queries (HYBRID, filter `{"is_latest": true}`, 5 results):
  1. A question on one number in the annual report -> a text chunk that
     holds the number.
  2. A question on the chief executive officer -> the CEO page (text and/or
     org chart).
  3. A question on the capital expenditure split -> the capex chart `figure`
     row.
- Queries go through `databricks api post .../indexes/<index>/query`.

### 3.6 Facts

- `sync_index` while a sync is already running raises `BadRequest`:
  "Index is not ready to sync yet. Pipeline is in state <X> ..."; during the
  initial build it is "Vector index <name> is not ready." The task 3 notebook
  treats any `BadRequest`/`ResourceConflict` matching `not ready` as success
  and re-raises everything else.
- A missing index gives `NotFound` (`ResourceDoesNotExist`) from `get_index`.
- To confirm task 3 triggered a sync, look at the index's sync pipeline
  (`delta_sync_index_spec.pipeline_id`): `databricks pipelines get <id>`
  shows a new update created during the task's run window.
- The sync pipeline can fail with RESOURCE_EXHAUSTED (Free Edition serverless
  limit); it retries by itself and completes within minutes. Task 3 still
  reports SUCCESS because it only triggers.
- `databricks vector-search-indexes query-index` (CLI 1.16.1) cannot parse
  the query response. Use `databricks api post` or the Python SDK.
- Index deletion is asynchronous (gone after ~10 s).

---

## 4. Operating rules

These rules apply to each person and each AI coding agent that works on the
pipeline.
- Do not DROP, DELETE, TRUNCATE or ALTER the bronze tables.
- Do not delete files in the bronze checkpoint or in `source_docs`.
- You can delete rows in `silver_chunks` (2.14 reset). You can create the
  silver checkpoint and the figure crops.
- Do not create, change or delete `hcsa_search_endpoint`. Do not change any
  index on it other than `silver_chunks_index`.
- Do not run `bundle deploy` or `bundle run` without approval from the owner.
- A new layer follows `docs/conventions.md` ("Adding a layer") and gets a
  section in this spec.
