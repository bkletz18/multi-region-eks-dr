#!/usr/bin/env bash
# Simulates a client: resolves the failover name, honors the 30s TTL, reads once per second.
# Usage: probe.sh <name-server> <name>
NS=$1; NAME=$2; TTL=30
target=""; resolved_at=0

# Ask Route 53's own name server. Without dig, ask the Route 53 API the same question.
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

while true; do
  now=$(date +%s)
  if [[ -z "$target" ]] || (( now - resolved_at >= TTL )); then
    target=$(resolve)
    resolved_at=$now
  fi
  out=$(curl -s -m 2 -w ' HTTP=%{http_code}' "http://$target/")
  region=$(echo "$out" | grep -o '"region":"[^"]*"' || echo '"region":"none"')
  code=$(echo "$out" | grep -o 'HTTP=[0-9]*')
  echo "$(date +%T) $code $region"
  sleep 1
done
