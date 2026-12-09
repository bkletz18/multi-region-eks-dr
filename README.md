# Multi-Region EKS Disaster Recovery

A work-order API that keeps accepting reads and writes through a full AWS regional outage.

Built for multi-region disaster recovery on Amazon EKS: Route 53 failover, a cluster in each of two regions, and a DynamoDB global table.

## The problem

Field technicians log maintenance work orders for plant equipment through an HTTP API. If that API goes down, work goes unrecorded, so it has to keep working even when an entire AWS region fails, not just a node or an Availability Zone.

I set two goals for a regional outage:

- **Recovery time (RTO):** clients are served from the other region within about a minute, with no manual steps.
- **Recovery point (RPO):** no write the API acknowledged (HTTP 201) is lost.

## Architecture

```mermaid
flowchart TB
    client([Technician client])

    subgraph r53["Route 53: api.(zone), failover routing, TTL 30 s"]
        hcE{{"Health check<br/>GET /readyz every 10 s"}}
        hcW{{"Health check<br/>GET /readyz every 10 s"}}
    end

    subgraph east["us-east-1 (primary)"]
        nlbE["NLB"] --> eksE["EKS: api pods x3<br/>ServiceAccount workorders-api"]
        agentE["Pod Identity agent"]
        ecrE[("ECR: workorders")]
        ddbE[("DynamoDB: workorders")]
    end

    subgraph west["us-west-2: hot standby (active/passive)"]
        nlbW["NLB"] --> eksW["EKS: api pods x3<br/>ServiceAccount workorders-api"]
        agentW["Pod Identity agent"]
        ecrW[("ECR: workorders replica")]
        ddbW[("DynamoDB: replica")]
    end

    iam["IAM role k8s-dr-workorders-api<br/>(Get/Put/Query/Scan on both copies)"]

    client -->|resolve| r53
    r53 -->|PRIMARY while healthy| nlbE
    r53 -.->|SECONDARY on failure| nlbW
    hcE -.-> nlbE
    hcW -.-> nlbW

    eksE -->|temporary credentials| agentE
    eksW -->|temporary credentials| agentW
    agentE -.-> iam
    agentW -.-> iam

    eksE -->|read/write| ddbE
    eksW -->|read/write| ddbW
    ddbE <-->|"global table replication (async)"| ddbW

    ecrE -->|cross-region replication| ecrW
    ecrE -.->|image pull| eksE
    ecrW -.->|image pull| eksW
```

Each region is self-contained: its own VPC, EKS cluster, load balancer, image registry and table copy. When us-east-1 fails, nothing in us-west-2 depends on it.

## Components

| Component | What it does | Defined in |
|---|---|---|
| API | FastAPI service; writes orders to DynamoDB when `TABLE_NAME` is set, otherwise to a local JSON file | [app/main.py](app/main.py), [app/Dockerfile](app/Dockerfile) |
| Regional networking | VPC with 2 public and 2 private subnets, internet gateway, free S3 gateway endpoint, default security group with no rules | [terraform/modules/vpc/](terraform/modules/vpc/) |
| EKS cluster | Control plane, node group (2 × t3.medium), IAM roles, and the VPC CNI, kube-proxy, CoreDNS and Pod Identity add-ons | [terraform/modules/eks/main.tf](terraform/modules/eks/main.tf) |
| Two-region wiring | Instantiates the VPC and EKS modules once per region (10.10.0.0/16 and 10.20.0.0/16) | [terraform/main.tf](terraform/main.tf), [terraform/providers.tf](terraform/providers.tf) |
| Image registry | ECR with immutable tags, scan on push, and replication to us-west-2 | [terraform/ecr.tf](terraform/ecr.tf) |
| Data | DynamoDB global table with a us-west-2 replica and point-in-time recovery in both regions | [terraform/dynamodb.tf](terraform/dynamodb.tf) |
| App identity | IAM role assumable only by EKS Pod Identity, linked to the `workorders-api` ServiceAccount in both clusters | [terraform/dynamodb.tf](terraform/dynamodb.tf) |
| DNS failover | Hosted zone, two `/readyz` health checks, and PRIMARY/SECONDARY CNAME records | [terraform/route53.tf](terraform/route53.tf) |
| Kubernetes base | Namespace, ServiceAccount and RBAC, Deployment, Service, NetworkPolicies, generated ConfigMap and Secret | [k8s/base/](k8s/base/) |
| Regional overlays | ECR image, region settings, table name, public NLB and its ingress policy | [k8s/overlays/us-east-1/](k8s/overlays/us-east-1/), [k8s/overlays/us-west-2/](k8s/overlays/us-west-2/) |
| Local overlay | Runs on kind with a PVC instead of DynamoDB, 1 replica, no public endpoint | [k8s/overlays/local/](k8s/overlays/local/) |
| Game day | Client probe, writer, an unattended run script, and the results report | [gameday/](gameday/) |

## Design decisions and trade-offs

**Hot standby (active/passive), not pilot light.** us-west-2 runs the same capacity as the primary all the time (3 pods on 2 nodes) but takes no traffic until failover. Pilot light would keep only the data tier running and scale up compute after an outage. That's cheaper, but starting nodes and pods adds minutes to recovery, and capacity in the DR region isn't guaranteed during a regional event, when everyone is failing over at once. I paid for idle capacity to keep RTO around a minute, and the game day measured this configuration. A smaller warm standby is a middle ground (see [What I'd do in production](#what-id-do-in-production)).

**DynamoDB global tables.** Each region reads and writes its own local copy (`AWS_REGION` in each overlay), and DynamoDB replicates in both directions. That makes the data tier active-active even though traffic is active-passive, so failover needs no database promotion step. The trade-offs:
- Replication is asynchronous, so a write acknowledged in one region may not have reached the other when that region fails.
- Concurrent updates to the same item are resolved by last writer wins. That's acceptable here because orders are created with random IDs and never updated.

**Pod Identity instead of the node role or access keys.** If the app used the node's IAM role, every pod on the node would share its DynamoDB access. Static access keys would need storing and rotating. With Pod Identity, only pods running as `workorders-api` get temporary credentials for a role scoped to the one table and its replica. It reuses the ServiceAccount the RBAC setup already defined, and one IAM role serves both clusters.

**ECR cross-region replication with immutable tags.** I push each image once to us-east-1, and ECR copies it to us-west-2. Each cluster pulls from its own region, so the DR region can still start pods while us-east-1's registry is unreachable. Immutable tags guarantee that `2.0` is the same image in both regions; a rebuild has to get a new tag.

**Kustomize base plus three overlays.** The base holds everything both clouds share. `us-east-1` and `us-west-2` differ only in region settings and image registry, and `local` swaps DynamoDB for a PVC through a patch, so I can work on kind at no cost. The `configMapGenerator` and `secretGenerator` add a content hash to each name, so changing config rolls the pods automatically. The API key comes from a gitignored `secrets.env` and is never committed.

**NetworkPolicies enforced by the VPC CNI.** The VPC CNI accepts NetworkPolicy objects but only enforces them with `enableNetworkPolicy` turned on in the add-on config. The policies are layered, and policies add up:
- `default-deny-ingress`: nothing reaches any pod unless something allows it
- `allow-frontend`: the allow rule for a future in-cluster web frontend (pods labeled `role=frontend`)
- `api-egress`: DNS to CoreDNS only
- `api-egress-aws`: the Pod Identity agent (169.254.170.23/32, TCP 80) and HTTPS (TCP 443) for AWS APIs
- `allow-public` (regional overlays only): load balancer and health check traffic on 8000

**Nodes in public subnets instead of a NAT gateway.** A NAT gateway in each region costs more than this whole demo, so the nodes sit in public subnets and reach ECR, EKS and DynamoDB through the internet gateway. The cost is that every node has a public IP, which widens what's exposed if a security group rule is wrong. The private subnets exist but are unused. In production I'd move the nodes into them (see below).

**The built-in NLB controller instead of the AWS Load Balancer Controller.** A `Service` of type `LoadBalancer` with the `nlb` annotation gives each region a load balancer without installing a controller or its IAM role. The cost is fewer features: no IP targets, limited configuration, and no way to manage the load balancer from Terraform. Kubernetes creates it, so Terraform has to be given its DNS name.

**A 30-second DNS TTL.** Shorter means clients notice a failover sooner, but they make more DNS queries, and Route 53 charges per query. The game day showed the TTL is the largest single contributor to client-observed RTO (see below).

## Results

From the DR game day in [gameday/REPORT.md](gameday/REPORT.md). us-east-1 was failed by scaling its API to zero, while a client read once per second and a writer created one order per second. Both honored the 30-second TTL.

| Measure | Result |
|---|---|
| DNS failover (Route 53 switches its answer) | ~43 s |
| Client-observed RTO (first failed request → first success from us-west-2) | **59 s** |
| Failed client reads | 32 of 278, all during the failover window |
| Writes attempted / acknowledged | 273 / 235 |
| Acknowledged writes lost | **0** of 235 |
| Failback | no failed requests; traffic back on us-east-1 61 s after scale-up |

On RPO: **0 acknowledged writes were lost in this test.** The 38 failed writes got no response, so the client knew they weren't saved. That's unavailability, not data loss. But global table replication is asynchronous, and this test took down only the app tier, while DynamoDB in us-east-1 stayed up. In a real regional failure, writes acknowledged in us-east-1 just before the failure might not have replicated yet. So the honest claim is that **RPO is near zero, not guaranteed to be zero.**

## Lessons from operating it

**Pod Identity needs its own egress rule.** When I first deployed the DynamoDB version, the new pods crash-looped with `Connect timeout on endpoint URL: "http://169.254.170.23/v1/credentials"`. My DNS-only egress policy was blocking the Pod Identity agent's link-local address. boto3 fetches credentials when the client is created, so the pods failed at startup rather than on the first request. `maxUnavailable: 0` kept the old pods serving, so users saw nothing. The fix was `api-egress-aws`, which allows the agent on TCP 80 and AWS APIs on TCP 443.

**Overlay resources silently landed in `default`.** The base's `namespace: workorders` only applies to files listed in the base. The NLB Service I added in the overlays had no namespace, so `kubectl apply` reported `created` while `kubectl get svc -n workorders` found nothing, and a load balancer had been created for the copy in `default`. Setting `namespace:` in each overlay's `kustomization.yaml` fixed it. A strategic merge patch hit the same problem in another form: it has to name the namespace of the object it targets, or it matches nothing.

**Kubernetes-created load balancers block `terraform destroy`.** Terraform doesn't know the NLBs exist, and the NLBs keep network interfaces in the subnets, so the VPCs can't be deleted while they're up. Teardown has to delete the `LoadBalancer` Services first and wait until AWS shows the load balancers gone.

**The DNS TTL dominates client-observed RTO.** Route 53 switched its answer in about 43 seconds, but clients saw 59 seconds of failures, because they kept calling the dead load balancer until their cached answer expired. Speeding up health checks gains less than shortening the TTL or making the client look DNS up again after a connection failure.

## How to deploy

**Prerequisites:** Terraform ≥ 1.10, AWS CLI v2, kubectl, Docker, an S3 bucket for Terraform state, and a public hosted zone name. The zone doesn't have to be a domain you own if you query Route 53's name servers directly. Names under `example.com` are rejected by Route 53.

**1. Configure.** Create these gitignored files:

```hcl
# terraform/backend.hcl
bucket       = "<state-bucket>"
key          = "k8s-dr/terraform.tfstate"
region       = "us-east-1"
encrypt      = true
use_lockfile = true
```

Look up the current default EKS version for `kubernetes_version`:

```bash
aws eks describe-cluster-versions --default-only --query 'clusterVersions[0].clusterVersion' --output text
```

```hcl
# terraform/personal.auto.tfvars
kubernetes_version = "<eks-version>"   # from the lookup above
admin_cidr         = "<your-ip>/32"
dr_zone            = "<zone-name>"
lb_dns_east        = "pending"   # filled in at step 4
lb_dns_west        = "pending"
```

```bash
echo "API_KEY=<choose-a-key>" > k8s/base/secrets.env
```

**2. Build everything except DNS (about 20 minutes).** Route 53 needs the load balancer names, which only exist after Kubernetes creates them, so the first apply targets the rest. Each module is targeted whole: targeting only a dependent resource would pull in just the parts it references, for example a VPC without its internet gateway or route tables.

```bash
cd terraform
terraform init -backend-config=backend.hcl
terraform apply \
  -target=module.vpc_east -target=module.vpc_west \
  -target=module.eks_east -target=module.eks_west \
  -target=aws_ecr_repository.workorders \
  -target=aws_ecr_replication_configuration.to_west \
  -target=aws_iam_role_policy.workorders_api \
  -target=aws_eks_pod_identity_association.east \
  -target=aws_eks_pod_identity_association.west
cd ..
```

**3. Push the image and deploy both regions.**

```bash
REPO=$(terraform -chdir=terraform output -raw ecr_repository_url)
aws ecr get-login-password --region us-east-1 | docker login --username AWS --password-stdin "${REPO%%/*}"
docker build -t "$REPO:2.0" app/ && docker push "$REPO:2.0"

aws eks update-kubeconfig --region us-east-1 --name k8s-dr-east --alias east
aws eks update-kubeconfig --region us-west-2 --name k8s-dr-west --alias west
kubectl apply -k k8s/overlays/us-east-1 --context east
kubectl apply -k k8s/overlays/us-west-2 --context west
```

Before the two `kubectl apply` lines, put your AWS account ID into both regional overlays:

```bash
ACCOUNT_ID=$(aws sts get-caller-identity --query Account --output text)
sed -i "s/ACCOUNT_ID/$ACCOUNT_ID/" k8s/overlays/*/kustomization.yaml
```

**4. Add DNS failover.** Copy the load balancer names into `personal.auto.tfvars`, then apply the rest:

```bash
kubectl get svc api-public -n workorders --context east -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'
kubectl get svc api-public -n workorders --context west -o jsonpath='{.status.loadBalancer.ingress[0].hostname}'
terraform -chdir=terraform apply
```

**5. Verify, and run a game day.**

```bash
NS=$(terraform -chdir=terraform output -json dr_name_servers | jq -r '.[0]')
dig +short @"$NS" "api.<zone-name>" CNAME   # should be the us-east-1 NLB
./gameday/run.sh                             # about 8 minutes; fails us-east-1 and back
```

`run.sh` uses `api.workorders-dr.internal`; change `NAME` at the top for another zone.

**Local development (no AWS):** `kubectl apply -k k8s/overlays/local --context kind-cka`, after loading the image with `kind load docker-image`.

## How to destroy

The order matters. Kubernetes-created load balancers block VPC deletion, and the replicated ECR repository isn't in Terraform state.

```bash
kubectl delete svc api-public -n workorders --context east
kubectl delete svc api-public -n workorders --context west
# wait until both are gone
aws elbv2 describe-load-balancers --region us-east-1 --query 'LoadBalancers[].DNSName'
aws elbv2 describe-load-balancers --region us-west-2 --query 'LoadBalancers[].DNSName'

terraform -chdir=terraform destroy
aws ecr delete-repository --repository-name workorders --region us-west-2 --force

kubectl config delete-context east
kubectl config delete-context west
```

## What I'd do in production

| Area | Change |
|---|---|
| Edge security | HTTPS with ACM certificates and AWS WAF in front of each region; reads are currently public |
| Standby cost | Scale us-west-2 down to a true warm standby (1 replica, a smaller node group) and let autoscaling grow it after failover. It costs less, but RTO gets longer while pods and nodes scale up, and the extra capacity isn't guaranteed during a regional event |
| Load balancing | AWS Load Balancer Controller, for IP targets, TLS and health check tuning |
| Network | Nodes in private subnets, with NAT gateways or VPC interface endpoints (ECR, STS, EKS) plus the DynamoDB gateway endpoint; egress narrowed from `0.0.0.0/0:443` |
| Secrets | External Secrets Operator syncing from AWS Secrets Manager (replicated to both regions) instead of a local `secrets.env` |
| Authentication | Real user authentication (for example OIDC) instead of a shared API key |
| Readiness | `/readyz` that checks DynamoDB, so a broken data path fails the health check, not just a dead process |
| Clients | Retries with backoff that look DNS up again after a connection failure, instead of waiting out the TTL |
| Delivery | A CI pipeline that tests, scans and pushes images, and checks Terraform with `fmt`, `validate`, `plan` and a policy scanner |
| Deployment | GitOps (Argo CD or Flux) applying the overlays to both clusters from this repo |
| Operations | Scheduled game days, alarms on the Route 53 health checks, and a runbook for failback |

## Repository layout

```
app/          FastAPI service and Dockerfile
k8s/          Kustomize base and overlays (local, us-east-1, us-west-2)
terraform/    Root config (both regions, ECR, DynamoDB, Route 53) and vpc/eks modules
gameday/      DR game day scripts, logs and report
labs/         Kubernetes practice manifests, separate from the project
```
