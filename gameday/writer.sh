#!/usr/bin/env bash
# Writes one order per second through the failover name; logs acknowledged order IDs.
# Usage: writer.sh <name-server> <name> <api-key>
NS=$1; NAME=$2; KEY=$3; TTL=30
target=""; resolved_at=0; n=0

if ! command -v dig >/dev/null; then
  ZONE_ID=$(aws route53 list-hosted-zones-by-name --dns-name "${NAME#*.}" \
    --query 'HostedZones[0].Id' --output text | sed 's#/hostedzone/##')
fi
resolve() {
  if command -v dig >/dev/null; then
    dig +short @"$NS" "$NAME" CNAME
  else
    aws route53 test-dns-answer --hosted-zone-id "$ZONE_ID" --record-name "$NAME" \
      --record-type CNAME --query 'RecordData[0]' --output text
  fi | sed 's/\.$//'
}
order_id() {  # read .id from the JSON response
  if command -v jq >/dev/null; then jq -r .id
  else python3 -c 'import json,sys; print(json.load(sys.stdin)["id"])'; fi
}

while true; do
  now=$(date +%s)
  if [[ -z "$target" ]] || (( now - resolved_at >= TTL )); then
    target=$(resolve)
    resolved_at=$now
  fi
  n=$((n+1))
  resp=$(curl -s -m 2 -o - -w '\n%{http_code}' -X POST "http://$target/orders" \
    -H "X-API-Key: $KEY" -H "Content-Type: application/json" \
    -d "{\"asset\":\"gameday\",\"issue\":\"seq-$n\"}")
  code=$(echo "$resp" | tail -1)
  if [[ "$code" == "201" ]]; then
    echo "$resp" | head -1 | order_id >> gameday/acked.txt
  fi
  echo "$(date +%T) seq-$n HTTP=$code"
  sleep 1
done
