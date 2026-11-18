# AI Search index checks (run by hand, NOT part of the pipeline)

Index: `doc_intelligence.multimodal_rag.silver_chunks_index` on `hcsa_search_endpoint`.
Run from the project root.

## 1. Status and row count

```bash
databricks vector-search-indexes get-index doc_intelligence.multimodal_rag.silver_chunks_index \
  --profile DEFAULT -o json | jq '.status | {ready, indexed_row_count, message}'

databricks experimental aitools tools query \
  "SELECT count(*) AS silver_rows FROM doc_intelligence.multimodal_rag.silver_chunks" --profile DEFAULT
```

Expect `ready: true` and `indexed_row_count` = `silver_rows`. After a job run, the sync
started by task `silver_chunks_index_sync` runs in the background, so the count can lag
for a few minutes.

## 2. Test queries (HYBRID, filter `{"is_latest": true}`, 5 results)

| # | Question | Expect |
|---|---|---|
| 1 | How many flats were completed in FY2023? | a text chunk containing 18,450 |
| 2 | Who is the chief executive officer of the agency? | the CEO page (text and/or org chart) |
| 3 | What was the agency's capital expenditure in FY2023 and how was it split? | a `figure` row (capital expenditure chart) |

`databricks vector-search-indexes query-index` (CLI 1.16.1) fails to parse the response
("cannot unmarshal string into Go value"), so the query goes through `databricks api post`.

```bash
q() {
  databricks api post /api/2.0/vector-search/indexes/doc_intelligence.multimodal_rag.silver_chunks_index/query \
    --profile DEFAULT --json "$(jq -n --arg q "$1" '{
      query_text: $q, query_type: "HYBRID", num_results: 5,
      filters_json: "{\"is_latest\": true}",
      columns: ["chunk_id", "chunk_type", "doc_name", "chunk_to_retrieve"]}')" |
  jq -r '.result.data_array[] | "\(.[1])\t\(.[0])\tscore=\(.[-1])\n  \(.[3][0:200] | gsub("\n"; " "))"'
}
q "How many flats were completed in FY2023?"
q "Who is the chief executive officer of the agency?"
q "What was the agency's capital expenditure in FY2023 and how was it split?"
```

The score is the last element of each row in `data_array`. Text chunk bodies are about 1,200
characters (max 2,000) after a `Document:` / `Section:` / `Pages:` header, so the expected fact
may sit past the 200-character preview. Expected result: Q1 finds the text chunk with the
number of flats at rank 1. Q2 finds the org chart chunk or the CEO page chunk in the top 2.
Q3 finds the capital expenditure chart figure at rank 1.
