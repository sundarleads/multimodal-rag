#!/bin/sh
# Legacy external-model serving endpoint (reference only - NOT used by the pipeline).
# Needs the secret first:
#   databricks secrets create-scope doc_rag --profile DEFAULT
#   databricks secrets put-secret doc_rag openai_key --profile DEFAULT
# Run from the project root:  sh src/endpoints/serving/create.sh
set -e
databricks serving-endpoints create --json @src/endpoints/serving/openai_byok_endpoint.json --profile DEFAULT
databricks serving-endpoints get openai-byok --profile DEFAULT -o json | jq '.state'
