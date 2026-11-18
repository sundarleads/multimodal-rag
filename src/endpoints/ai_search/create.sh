#!/bin/sh
# One-time setup for the AI Search (Vector Search) endpoint and the silver_chunks_index.
# Safe to re-run: existing objects are reported, not recreated. Only the index below is touched;
# the shared endpoint and any other index on it are never changed.
# Run from the project root:  sh src/endpoints/ai_search/create.sh
set -e
PROFILE=DEFAULT
DIR=src/endpoints/ai_search
ENDPOINT=hcsa_search_endpoint
INDEX=doc_intelligence.multimodal_rag.silver_chunks_index
CONFIG=silver_chunks_index.json

echo "== Endpoint: $ENDPOINT"
if databricks vector-search-endpoints get-endpoint "$ENDPOINT" --profile "$PROFILE" -o json >/dev/null 2>&1; then
  echo "exists (shared, not changed):"
  databricks vector-search-endpoints get-endpoint "$ENDPOINT" --profile "$PROFILE" -o json | jq '{name, endpoint_type, status: .endpoint_status.state, num_indexes}'
else
  echo "missing -> creating (Free Edition allows ONE endpoint)"
  databricks vector-search-endpoints create-endpoint --json @"$DIR/hcsa_search_endpoint.json" --profile "$PROFILE"
fi

echo "== Index: $INDEX"
if databricks vector-search-indexes get-index "$INDEX" --profile "$PROFILE" -o json >/dev/null 2>&1; then
  echo "exists:"
else
  echo "missing -> creating"
  databricks vector-search-indexes create-index --json @"$DIR/$CONFIG" --profile "$PROFILE" >/dev/null
fi
databricks vector-search-indexes get-index "$INDEX" --profile "$PROFILE" -o json | jq '{name, ready: .status.ready, message: .status.message, indexed_row_count: .status.indexed_row_count}'
