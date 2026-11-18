# Multimodal RAG on DABs - cost tracking specification (version 1)

This file describes how to measure the cost of the pipeline and of the tools
around it. The pipeline design is in `spec/multimodal-rag-v1.md`. This file
covers cost only.

## 0. Rules

- Read only. Cost analysis never changes pipeline tables, jobs or endpoints.
- All cost analysis is in `cost/notebooks/`, as notebooks only (SQL cells
  inside the notebooks). Never put it in `src/` or `tests/`.
- `cost/` is deployed with the bundle, so you can run the notebooks in the
  workspace. No job runs them.
- Notebook rule exception: these are analysis notebooks, so result cells
  (`.show()` and tables) ARE allowed here. Pipeline notebooks do not allow them.
- Timezone: SGT (`spark.sql.session.timeZone = Asia/Singapore` in the setup
  cell). Usage dates in the system tables are UTC. Convert them before you
  group by day.
- Free Edition may not show every system table. If a table is missing, say
  so, and name the UI page that shows the same data. Never guess numbers.

## 1. Layout

```
spec/cost-tracking-v1.md          this file
cost/
  notebooks/
    01_discover_system_tables.ipynb   which billing / serving / gateway tables exist
    02_databricks_usage.ipynb         usage + list-price cost per day and product
    03_llm_token_usage.ipynb          calls and tokens per provider service / endpoint
    04_cost_per_unit.ipynb            cost per document, per 1,000 chunks, summary
```

## 2. What we measure

| # | Cost item | Source |
|---|---|---|
| A | `ai_parse_document` (bronze) | `system.billing.usage` (AI Functions / billing_origin_product) |
| B | Serverless job compute (`doc_rag_pipeline`, all 3 tasks) | `system.billing.usage` (job_id in `usage_metadata`) |
| C | AI Search: endpoint `hcsa_search_endpoint` + index sync/embeddings | `system.billing.usage` (vector search SKUs) |
| D | Embedding model `databricks-gte-large-en` | `system.billing.usage` (Foundation Model API SKUs) |
| E | GPT-5.4 mini via provider service `personal-openai-gpt-5-4-mini` (figure descriptions, context sentences, LLM reranker in the evaluation) | AI Gateway / serving usage table (tokens); real money on the OpenAI usage page (own key) |
| F | Claude Max via provider service `personal-claude-max-subscription` (Claude Code) | AI Gateway usage table (tokens only; flat subscription, no per-token dollars) |
| G | Other models used in tests (`openai-byok` endpoint, Playground models) | serving / gateway usage table |

Cost = usage quantity x list price (`system.billing.list_prices`, the price
that is valid on the usage date). Free Edition list prices are not money
that is charged. Report them as "list-price equivalent".

## 3. Steps

1. **Discover** (`01` notebook): list the tables in `system.billing`,
   `system.serving`, `system.ai_gateway` (and any similar schema) that this
   workspace can read. Report what exists and what is missing.
2. **Databricks usage** (`02` notebook): from the start date (`START`) to
   today (SGT), get usage and list-price cost per day and per
   `billing_origin_product` / `sku_name`. Label items A-D. Also show the
   cost per job for `doc_rag_pipeline`.
3. **LLM tokens** (`03` notebook): get calls, input tokens and output tokens
   per day for items E-G. If the table splits by request type, separate the
   silver pipeline calls (figures, context) from interactive use.
4. **Cost per unit** (`04` notebook): for the silver pipeline, calculate:
   - per document: `ai_parse_document` cost + job compute + LLM tokens
   - per 1,000 chunks: embedding + LLM context tokens
   Use the row counts in `silver_chunks` and the model calls of a measured
   silver job run.
5. **Summary**: make one table with items A-G (quantity, unit, list-price
   cost or tokens) and the cost per document. Add an estimate for a new
   document set (number of pages x cost per page).

## 4. Notes for reading the numbers

- Bronze `ai_parse_document` runs one time per file version. A silver
  reprocess does NOT run it again.
- The AI Search endpoint is shared with other projects. Its standing cost is
  not all for this pipeline. Report the endpoint total and note the share.
- Index re-embedding covers only changed rows (Change Data Feed).
- Check the OpenAI spend on the OpenAI usage page. Compare its token count
  with item E.

## 5. Reference figures (sample document set)

These figures come from the 5 sample documents (2 annual reports and 3
financial statement files). All Databricks figures are list-price
equivalents on Free Edition.

| Unit | Cost (USD) |
|---|---|
| Cost per document | 0.37 to 0.48 |
| `ai_parse_document` per page | 0.0022 |
| Bronze compute per page | 0.0028 |
| Silver compute per document | 0.055 |
| One described figure (LLM) | 0.0028 |
| Context sentences per 1,000 chunks | 0.43 |
| Embedding per 1,000 chunks | 0.056 |

Known gaps in the system tables on Free Edition:
- `billing.account_prices` and `billing.attributed_usage` are empty, so the
  notebooks use list prices.
- AI Search sync pipelines are not in `lakeflow.pipelines`. Their usage is in
  `billing.usage` by `usage_metadata.dlt_pipeline_id`.
- `billing.usage` arrives several hours after the usage.
  `ai_gateway.usage` and `serving.endpoint_usage` are near real time.
