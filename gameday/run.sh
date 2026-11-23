#!/usr/bin/env bash
# Runs the whole game day unattended: baseline, outage, failback, RPO check.
# Usage (from ~/project2): ./gameday/run.sh
cd ~/project2
NS=$(terraform -chdir=terraform output -json dr_name_servers | python3 -c 'import json,sys;print(json.load(sys.stdin)[0])')
NAME=api.workorders-dr.internal
KEY=$(sed -n 's/^API_KEY=//p' k8s/base/secrets.env)
rm -f gameday/acked.txt gameday/*.log
ev() { echo "$1 $(date +%T)" | tee -a gameday/events.log; }
restore() { kubectl scale deployment api -n workorders --replicas=3 --context east >/dev/null; }
abort() { ev "ABORT: $1"; kill $P $W 2>/dev/null; restore; exit 1; }
# wait (max 300s) until probe.log, after line $1, shows a 200 from region $2
wait_for() { local t=0; until tail -n +"$1" gameday/probe.log | grep -q "HTTP=200 \"region\":\"$2\""; do
  sleep 2; t=$((t+2)); [ $t -ge 300 ] && return 1; done; return 0; }

./gameday/probe.sh  "$NS" "$NAME"        > gameday/probe.log  2>&1 & P=$!
./gameday/writer.sh "$NS" "$NAME" "$KEY" > gameday/writer.log 2>&1 & W=$!
sleep 3; kill -0 $P 2>/dev/null && kill -0 $W 2>/dev/null || abort "probe/writer did not start: $(head -2 gameday/probe.log)"
wait_for 1 us-east-1 || abort "never got a 200 from us-east-1"
ev "TRAFFIC START"; sleep 60
tail -5 gameday/probe.log | grep -q 'HTTP=200 "region":"us-east-1"' || abort "baseline not healthy on us-east-1"

ev "OUTAGE START"
kubectl scale deployment api -n workorders --replicas=0 --context east >/dev/null
L=$(wc -l < gameday/probe.log); wait_for "$L" us-west-2 || abort "no failover within 5 min"; ev "RECOVERED ON WEST"
sleep 120

ev "FAILBACK START"
restore
L=$(wc -l < gameday/probe.log); wait_for "$L" us-east-1 || abort "no failback within 5 min"; ev "BACK ON EAST"
sleep 60
kill $P $W; wait 2>/dev/null; ev "TRAFFIC STOP"

aws dynamodb scan --table-name workorders --region us-west-2 \
  --query 'Items[].id.S' --output text | tr '\t' '\n' | sort > gameday/in-table.txt
sort gameday/acked.txt > gameday/acked-sorted.txt
echo "acknowledged: $(wc -l < gameday/acked-sorted.txt)"
echo "missing:      $(comm -23 gameday/acked-sorted.txt gameday/in-table.txt | wc -l)"
echo "probe lines:  $(wc -l < gameday/probe.log), non-200: $(grep -vc 'HTTP=200' gameday/probe.log)"
echo "writer lines: $(wc -l < gameday/writer.log), non-201: $(grep -vc 'HTTP=201' gameday/writer.log)"
