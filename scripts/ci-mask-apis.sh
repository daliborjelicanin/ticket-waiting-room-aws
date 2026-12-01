#!/usr/bin/env bash
# Registers the account's API Gateway ids with GitHub's log masking (D14), before any step can
# print one: the REST and WebSocket APIs are standing (foundation), and an id is the host part
# of every invoke URL, so the sweep or an error message would otherwise print it in a public log.
# The account id needs nothing: it is the AWS_ACCOUNT_ID secret, masked already.
set -euo pipefail
{
  aws apigateway get-rest-apis --query 'items[].id' --output text
  aws apigatewayv2 get-apis --query 'Items[].ApiId' --output text
} | tr '\t' '\n' | grep -v -E '^(None)?$' | while read -r id; do echo "::add-mask::$id"; done
echo "masked the account's API ids"
