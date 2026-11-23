# DR game day: us-east-1 regional outage

**Date:** 2026-11-23 · **Window:** 17:04:43–17:10:47 · **Run by:** `gameday/run.sh`

| Item | Result |
|---|---|
| Scenario | us-east-1 api scaled to 0 (simulated regional failure) |
| DNS failover (Route 53) | ~43 s (measured separately by polling Route 53's answer) |
| Client-observed RTO | **59 s** (first failed request 17:05:44 → first us-west-2 success 17:06:43) |
| Failed client reads | 32 of 278 (all during the failover window) |
| Writes attempted / acknowledged | 273 / 235 (38 failed with no response, never acknowledged) |
| Acknowledged writes lost (RPO) | **0** (all 235 acknowledged IDs found in the us-west-2 copy) |
| Failback RTO | **0 s of downtime**; traffic back on us-east-1 61 s after scale-up |

## Timeline

| Time | Event |
|---|---|
| 17:04:43 | Probe and writer start; all traffic on us-east-1 |
| 17:05:43 | `kubectl scale deployment api --replicas=0 --context east` |
| 17:05:44 | First failed read and write (HTTP 000: no healthy targets behind the us-east-1 NLB) |
| 17:06:42 | First write acknowledged by us-west-2 |
| 17:06:43 | First read served by us-west-2 |
| 17:08:44 | us-east-1 scaled back to 3 |
| 17:09:45 | Reads back on us-east-1, with no failed requests during failback |

## What drove the RTO
- **Health checks:** 2 failures × 10 s, plus the time for Route 53's checkers to agree. DNS switched after about 43 s.
- **DNS TTL:** the client cached the old answer for up to 30 s, so it kept calling the dead us-east-1 load balancer after DNS had already switched. 59 s is close to that worst case.
- **Failback was seamless:** us-west-2 stayed healthy and kept serving until DNS moved back, so users never saw an error.

## Why RPO = 0
- Both regions write to the same DynamoDB global table, and an order is acknowledged (HTTP 201) only after `put_item` succeeds.
- Requests that failed during the outage were never acknowledged, so the client knows to retry them. That is unavailability, not data loss.
- Caveat: this outage took down the app tier only. In a real regional failure, writes acknowledged in us-east-1 in the last second or so before the failure might not have replicated yet (global tables replicate asynchronously). That window is the true RPO.

## What I'd change
- **Lower the TTL to 10 s:** about 20 s faster recovery for clients that honor TTLs, at the cost of 3× more DNS queries (Route 53 charges per query).
- **Retry in the client:** a client that re-resolves DNS after a connection failure, rather than waiting out its TTL, would have hit the ~43 s DNS failover instead of 59 s.
- **Fast health checks / failure threshold 1:** cuts detection time, but a single network blip could then trigger a failover. Two false failovers a month can hurt more than slower detection.
- **Test a real dependency failure next:** this run simulated failure by scaling the app to 0. A stronger test would block DynamoDB in us-east-1 (for example, with a NetworkPolicy), so `/readyz` would also need to check the table.
