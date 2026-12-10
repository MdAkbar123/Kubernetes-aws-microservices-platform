# Self-Managed Production-Grade Kubernetes Cluster on AWS EC2

A hands-on, bottom-up Kubernetes infrastructure project built on **AWS EC2 ARM64 (`t4g`) instances** in Mumbai (`ap-south-1`) using Terraform and `kubeadm`—without managed Amazon EKS abstractions. The cluster runs the polyglot [`aws-containers/retail-store-sample-app`](https://github.com/aws-containers/retail-store-sample-app) microservices suite backed by five distinct data stores, isolated with Cilium zero-trust networking, exposed via AWS NLB and Kong Gateway API, monitored with Prometheus/Grafana, and stress-tested with `k6` and Chaos Mesh.

---

## Architecture Overview

```mermaid
flowchart TB
    Client([External Client]) -->|"TCP 80 / 443"| NLB["AWS Internet-Facing NLB<br/>(ap-south-1a, ap-south-1b)"]
    NLB -->|"NodePort 30080 / 30443"| Kong["Kong Gateway / KIC<br/>(kong-system)"]

    subgraph GeneralWorkers["k8s-worker-1 & k8s-worker-2 (workload=general)"]
        Kong -->|"HTTPRoute + ReferenceGrant<br/>Rate Limit 120 req/min"| UI["ui<br/>Spring Boot :8080"]
        UI --> Catalog["catalog<br/>Go :8080"]
        UI --> Carts["carts<br/>Spring Boot :8080"]
        UI --> Checkout["checkout<br/>NestJS :8080"]
        UI --> Orders["orders<br/>Spring Boot :8080"]
        Checkout --> Orders
    end

    subgraph DatabaseWorker["k8s-worker-3 (workload=database:NoSchedule)"]
        Catalog -->|"TCP 3306"| MySQL[("catalog-mysql<br/>MySQL 8.4 StatefulSet")]
        Carts -->|"TCP 8000"| Dynamo[("carts-dynamodb<br/>DynamoDB Local StatefulSet")]
        Checkout -->|"TCP 6379"| Redis[("checkout-redis<br/>Redis 8 StatefulSet")]
        Orders -->|"TCP 5432"| PG[("orders-postgres-rw<br/>CloudNativePG Cluster")]
        Orders -->|"TCP 5672"| RMQ[("orders-rabbitmq<br/>RabbitMQ Operator")]
    end

    subgraph Platform["Platform & Control Services"]
        Prom["Prometheus + Grafana<br/>(observability)"] -.->|"Scrape :8080"| GeneralWorkers
        Prom -.->|"Scrape :9187 / :15692"| DatabaseWorker
        Chaos["Chaos Mesh<br/>(chaos-testing)"] -.->|"PodChaos / NetworkChaos"| GeneralWorkers
    end
```

### Cluster Node Topology (`ap-south-1`)

| Node Name | Instance Type | Arch | EBS Root Disk | Role | Labels / Taints |
| :--- | :--- | :--- | :--- | :--- | :--- |
| `k8s-cp-1` | `t4g.medium` | ARM64 | 30 GB `gp3` | Control Plane (`kubeadm`) | `node-role.kubernetes.io/control-plane:NoSchedule` |
| `k8s-worker-1` | `t4g.large` | ARM64 | 40 GB `gp3` | General App & Platform Worker | `workload=general` |
| `k8s-worker-2` | `t4g.large` | ARM64 | 40 GB `gp3` | General App & Platform Worker | `workload=general` |
| `k8s-worker-3` | `t4g.large` | ARM64 | 50 GB `gp3` | Dedicated Database Worker | `workload=database`, Taint: `workload=database:NoSchedule` |

### Namespace Isolation Strategy

| Namespace | Purpose | Governance Controls |
| :--- | :--- | :--- |
| `retail-app` | 5 polyglot microservices (`ui`, `catalog`, `carts`, `checkout`, `orders`), `k6` load test, `netshoot-debug` | `ResourceQuota`, `LimitRange`, dedicated `ServiceAccount` per service, default-deny `NetworkPolicy` |
| `retail-data` | Stateful databases & message broker (MySQL, Postgres, RabbitMQ, DynamoDB Local + init Job, Redis) | Dedicated tainted node (`k8s-worker-3`; `carts-dynamodb-init` Job runs on `general` workers), `ebs-gp3` PVCs, default-deny `NetworkPolicy` |
| `kong-system` | Kong Ingress Controller & Gateway API (`Gateway`, `HTTPRoute`, `KongPlugin`) | Cross-namespace `ReferenceGrant` to `retail-app/ui` |
| `observability` | `kube-prometheus-stack` (Prometheus, Grafana, Alertmanager), `cluster-auditor-sa` | Persistent `ebs-gp3` storage, `ServiceMonitor` & `PrometheusRule` CRDs |
| `chaos-testing` | Chaos Mesh (`chaos-controller-manager`, `chaos-daemon`, `chaos-dashboard`) | Scoped fault injection (`PodChaos`, `NetworkChaos`) targeting `retail-app` |
| `cnpg-system` / `rabbitmq-system` / `cert-manager` | CloudNativePG Operator, RabbitMQ Cluster Operator, and `cert-manager` | Operator-scoped `NetworkPolicy` allow rules to `retail-data`; `cert-manager` manages RabbitMQ webhook certs |

---

## Technology Stack

| Layer | Technology / Image |
| :--- | :--- |
| **Infrastructure (IaC)** | Terraform (`hashicorp/aws ~> 5.0`, `tls ~> 4.0`, `local ~> 2.0`) — VPC, public subnets, SGs, IAM, EC2, NLB |
| **Bootstrap & Runtime** | `kubeadm` (Kubernetes `v1.37.4`), `containerd` on Ubuntu 24.04 ARM64 (`t4g`) |
| **CNI & Network Security** | Cilium CNI (eBPF dataplane + stateful `NetworkPolicy` enforcement, `policyCIDRMatchMode: [nodes]`) |
| **Storage** | AWS EBS CSI Driver (`node.hostNetwork: true`, `ebs-gp3` default `StorageClass`, `WaitForFirstConsumer`, encrypted) |
| **Ingress & Gateway API** | AWS NLB, Kong Ingress Controller (`konghq.com/kic-gateway-controller`), Gateway API `v1.5.1` (`v1`) |
| **Application Tier** | `public.ecr.aws/aws-containers/retail-store-sample-*` `1.6.3` (Java/Spring Boot, Go, Node.js/NestJS) |
| **Data Tier (StatefulSets)** | `mysql:8.4.13`, `redis:8.12.1-alpine`, `amazon/dynamodb-local:3.3.2` + `aws-cli` table init Job |
| **Data Tier (Operators)** | CloudNativePG (`postgresql:17.12-minimal-trixie`), RabbitMQ Cluster Operator (`rabbitmq:4.3.8-management`) + `cert-manager` |
| **Observability** | `kube-prometheus-stack` (Prometheus, Grafana, Alertmanager, `kube-state-metrics`) |
| **Resilience & Chaos** | `autoscaling/v2` HPAs, `policy/v1` PDBs, `grafana/k6:1.8.3`, Chaos Mesh (`containerd` socket) |

---

## Repository Structure

```text
.
├── 00-infra/
│   ├── terraform/                                  # AWS VPC, SGs, IAM, SSH key, 4x t4g EC2, NLB, auto-bootstrap
│   │   ├── main.tf
│   │   ├── vpc.tf
│   │   ├── security-groups.tf
│   │   ├── iam.tf
│   │   ├── ec2.tf
│   │   ├── nlb.tf
│   │   ├── variables.tf
│   │   └── outputs.tf
│   └── scripts/                                    # Executed automatically by Terraform (or manually via SSH)
│       ├── 01-common-node-prep.sh
│       ├── 02-init-control-plane.sh
│       ├── 03-join-worker.sh
│       └── 04-label-taint-nodes.sh
└── k8s/
    ├── 01-cluster-addons/
    │   ├── cni/cilium-values.yaml
    │   ├── storage/
    │   │   ├── ebs-csi-values.yaml
    │   │   └── storageclass-gp3.yaml
    │   ├── metrics-server/metrics-server.yaml
    │   └── operators/
    │       ├── install-operators.sh                # Gateway API CRDs, Kong, CNPG, RabbitMQ Operator
    │       └── kong-helm-values.yaml
    ├── 02-foundation/
    │   ├── 00-namespaces.yaml
    │   ├── 01-resource-quota.yaml
    │   ├── 02-limit-range.yaml
    │   ├── 03-serviceaccounts.yaml
    │   ├── 04-role-rolebinding.yaml
    │   └── 05-clusterrole-binding.yaml
    ├── 03-data-tier/
    │   ├── secrets/                                # *.example.yaml templates (populate real *.yaml locally)
    │   ├── dynamodb/
    │   │   ├── service.yaml
    │   │   ├── statefulset.yaml
    │   │   └── init-table-job.yaml                 # One-shot Job creating DynamoDB table 'Items'
    │   ├── mysql/
    │   ├── redis/
    │   ├── postgres-cnpg/cluster.yaml
    │   └── rabbitmq-operator/rabbitmq-cluster.yaml
    ├── 04-app-tier/
    │   ├── ui/                                     # ConfigMap, Deployment, Service
    │   ├── catalog/                                # Secret template, ConfigMap, Deployment, Service
    │   ├── carts/                                  # Secret template, ConfigMap, Deployment, Service
    │   ├── checkout/                               # Secret template, ConfigMap, Deployment, Service
    │   ├── orders/                                 # Secret template, ConfigMap, Deployment, Service
    │   ├── debug/netshoot-pod.yaml
    │   └── network-policies/                       # Default-deny + DNS, Kong, Prometheus, app->DB, operator rules
    ├── 05-gateway-api/
    │   ├── 00-gatewayclass.yaml
    │   ├── 01-tls-secret.example.yaml
    │   ├── 02-gateway.yaml
    │   ├── 03-referencegrant.yaml
    │   ├── 04-kongplugin-ratelimit.yaml
    │   └── 05-httproute-ui.yaml
    ├── 06-observability/
    │   ├── kube-prometheus-values.yaml
    │   ├── servicemonitors/                        # retail-apps-sm.yaml, kong-gateway-sm.yaml, rabbitmq-sm.yaml
    │   ├── alerts/retail-prometheus-rules.yaml
    │   └── dashboards/retail-slo-dashboard-cm.yaml
    └── 07-resilience/
        ├── hpa-retail-apps.yaml                    # HPAs for carts, checkout, orders
        ├── hpa/
        │   ├── ui-hpa.yaml
        │   └── catalog-hpa.yaml
        ├── pdb/retail-pdbs.yaml                    # PDBs for all 5 apps + 4 single-replica data stores
        ├── load-test/
        │   ├── k6-script-configmap.yaml
        │   └── k6-job.yaml
        └── chaos/
            ├── chaos-mesh-values.yaml
            ├── pod-kill-catalog.yaml
            └── network-delay-orders.yaml
```

---

## Prerequisites & Secret Management

* **Local tools:** `terraform` (`>= 1.5`), `aws` CLI (configured credentials for `ap-south-1`), `kubectl`, `helm`, `ssh`/`scp`, and `curl`.
* **Secrets policy:** Real credentials must never be committed to Git. Before applying Phases 3 and 4, copy each `*.example.yaml` template to its real `.yaml` file and replace placeholder passwords:
  * `k8s/03-data-tier/secrets/{mysql,redis,postgres,rabbitmq}-secret.yaml`
  * `k8s/04-app-tier/{catalog,carts,checkout,orders}/secret.yaml` (Kubernetes `secretKeyRef` cannot read across namespaces, so matching credentials are created in `retail-app`).

---

## Deployment Guide

### Phase 0: Provision AWS Infrastructure & Bootstrap Nodes (`00-infra/`)

`00-infra/terraform` provisions the VPC, public subnets across 2 AZs in `ap-south-1`, Security Groups, IAM instance profile (`AmazonEBSCSIDriverPolicy` + `AmazonSSMManagedInstanceCore` with IMDSv2 hop limit `3`), an auto-generated SSH key (`retail-k8s-dev-key.pem`), 4 `t4g` EC2 nodes (`source_dest_check = false`), and the internet-facing NLB. With `enable_auto_bootstrap = true` (default), Terraform automatically runs `01-common-node-prep.sh` on all 4 nodes, `02-init-control-plane.sh` on `k8s-cp-1`, `03-join-worker.sh` on `k8s-worker-{1,2,3}`, and `04-label-taint-nodes.sh` on `k8s-cp-1`.

```bash
cd 00-infra/terraform
terraform init
terraform plan
terraform apply

# Inspect outputs (node IPs, NLB DNS, SSH commands)
terraform output

# Copy kubeconfig to your workstation and switch the API endpoint to k8s-cp-1's public IP
mkdir -p ~/.kube
eval "$(terraform output -raw kubeconfig_scp_command)"
CP_PUBLIC_IP=$(terraform output -raw control_plane_public_ip)
CP_PRIVATE_IP=$(terraform output -raw control_plane_private_ip)
sed -i "s|https://${CP_PRIVATE_IP}:6443|https://${CP_PUBLIC_IP}:6443|" ~/.kube/retail-k8s-config
export KUBECONFIG=~/.kube/retail-k8s-config

# Return to the repository root before applying k8s/ manifests
cd ../..
```

*(Run Helm commands in Phases 1, 6, and 7 from your local workstation using that `KUBECONFIG`, or install `helm` on `k8s-cp-1` if running from the control plane where `/home/ubuntu/.kube/config` is preconfigured.)*

### Phase 1: Cluster Add-ons & Operators (`k8s/01-cluster-addons/`)

```bash
# 1. Install Cilium CNI (Pod CIDR 10.244.0.0/16)
helm repo add cilium https://helm.cilium.io/
helm repo update cilium
helm upgrade --install cilium cilium/cilium \
  --namespace kube-system \
  -f k8s/01-cluster-addons/cni/cilium-values.yaml \
  --wait

# Verify all 4 nodes transition to Ready
kubectl get nodes -o wide

# 2. Install AWS EBS CSI Driver & default ebs-gp3 StorageClass
helm repo add aws-ebs-csi-driver https://kubernetes-sigs.github.io/aws-ebs-csi-driver
helm repo update aws-ebs-csi-driver
helm upgrade --install aws-ebs-csi-driver aws-ebs-csi-driver/aws-ebs-csi-driver \
  --namespace kube-system \
  -f k8s/01-cluster-addons/storage/ebs-csi-values.yaml \
  --wait

kubectl apply -f k8s/01-cluster-addons/storage/storageclass-gp3.yaml

# 3. Install Metrics Server and patch with --kubelet-insecure-tls
kubectl apply -f k8s/01-cluster-addons/metrics-server/metrics-server.yaml
kubectl patch deployment metrics-server -n kube-system --type='json' \
  -p='[{"op": "add", "path": "/spec/template/spec/containers/0/args/-", "value": "--kubelet-insecure-tls"}]'
kubectl -n kube-system rollout status deployment/metrics-server

# 4. Install cert-manager (required by RabbitMQ Cluster Operator webhook Certificates)
helm repo add jetstack https://charts.jetstack.io
helm repo update jetstack
helm upgrade --install cert-manager jetstack/cert-manager \
  --namespace cert-manager \
  --create-namespace \
  --set crds.enabled=true \
  --wait

# 5. Install Gateway API CRDs (v1.5.1), Kong, CloudNativePG, and RabbitMQ Operator
chmod +x k8s/01-cluster-addons/operators/install-operators.sh
./k8s/01-cluster-addons/operators/install-operators.sh
```

### Phase 2: Foundation, Quotas & RBAC (`k8s/02-foundation/`)

```bash
kubectl apply -f k8s/02-foundation/

# Verify least-privilege RBAC impersonation
kubectl auth can-i list pods -n retail-app --as=system:serviceaccount:retail-app:debug-sa                    # yes
kubectl auth can-i list secrets -n retail-app --as=system:serviceaccount:retail-app:debug-sa                 # no
kubectl auth can-i list nodes --as=system:serviceaccount:observability:cluster-auditor-sa                    # yes
kubectl auth can-i list secrets --all-namespaces --as=system:serviceaccount:observability:cluster-auditor-sa # no
```

### Phase 3: Data Tier (`retail-data` on `k8s-worker-3`)

Create real secret files from `k8s/03-data-tier/secrets/*.example.yaml` first, then deploy all five backing stores:

```bash
# Apply Secrets FIRST (required for RabbitMQ operator & CloudNativePG bootstrap)
kubectl apply -f k8s/03-data-tier/secrets/mysql-secret.yaml \
  -f k8s/03-data-tier/secrets/redis-secret.yaml \
  -f k8s/03-data-tier/secrets/postgres-secret.yaml \
  -f k8s/03-data-tier/secrets/rabbitmq-secret.yaml

# Deploy StatefulSets, DynamoDB table init Job, and Operator Custom Resources
kubectl apply -f k8s/03-data-tier/dynamodb/ \
  -f k8s/03-data-tier/mysql/ \
  -f k8s/03-data-tier/redis/ \
  -f k8s/03-data-tier/postgres-cnpg/cluster.yaml \
  -f k8s/03-data-tier/rabbitmq-operator/rabbitmq-cluster.yaml

# Verify DB pods land on k8s-worker-3, PVCs bind via ebs-gp3, and carts-dynamodb-init completes
kubectl get pods,jobs,pvc,svc -n retail-data -o wide
```

### Phase 4: Application Tier & Zero-Trust Network Policies (`retail-app`)

Create real app secrets from `k8s/04-app-tier/{catalog,carts,checkout,orders}/secret.example.yaml`, deploy all five microservices, and enforce Cilium `NetworkPolicy` isolation:

```bash
# Apply app secrets and manifests (avoiding *.example.yaml templates)
kubectl apply -f k8s/04-app-tier/ui/

for svc in catalog carts checkout orders; do
  kubectl apply \
    -f "k8s/04-app-tier/${svc}/secret.yaml" \
    -f "k8s/04-app-tier/${svc}/configmap.yaml" \
    -f "k8s/04-app-tier/${svc}/deployment.yaml" \
    -f "k8s/04-app-tier/${svc}/service.yaml"
done

# Verify rollouts across k8s-worker-1 and k8s-worker-2
kubectl get pods -n retail-app -o wide

# Enforce zero-trust default-deny + explicit allow rules
kubectl apply -f k8s/04-app-tier/network-policies/
```

### Phase 5: Kong Gateway API Ingress (`kong-system`)

*(HTTP port `80` is active by default; HTTPS port `443` is pre-wired on the NLB and Kong, and commented out in `k8s/05-gateway-api/02-gateway.yaml` until a TLS Secret is created from `01-tls-secret.example.yaml`.)*

```bash
kubectl apply -f k8s/05-gateway-api/00-gatewayclass.yaml \
  -f k8s/05-gateway-api/02-gateway.yaml \
  -f k8s/05-gateway-api/03-referencegrant.yaml \
  -f k8s/05-gateway-api/04-kongplugin-ratelimit.yaml \
  -f k8s/05-gateway-api/05-httproute-ui.yaml

# Verify Gateway and HTTPRoute status
kubectl get gatewayclass,gateway,httproute -n kong-system
kubectl get referencegrant -n retail-app

# Test storefront through the AWS NLB (HTTP :80 -> NodePort :30080)
NLB_DNS=$(terraform -chdir=00-infra/terraform output -raw nlb_dns_name)
curl -i -s "http://${NLB_DNS}/" | head -n 15
# Open http://${NLB_DNS}/, /catalog, or /topology in a browser (120 req/min rate limit enforced by Kong)
```

### Phase 6: Observability (`observability`)

Update `grafana.adminPassword` in `k8s/06-observability/kube-prometheus-values.yaml` (or override it via `--set grafana.adminPassword=<password>`) before installing:

```bash
helm repo add prometheus-community https://prometheus-community.github.io/helm-charts
helm repo update prometheus-community

helm upgrade --install kube-prometheus-stack prometheus-community/kube-prometheus-stack \
  --namespace observability \
  -f k8s/06-observability/kube-prometheus-values.yaml \
  --wait

kubectl apply -f k8s/06-observability/servicemonitors/ \
  -f k8s/06-observability/alerts/ \
  -f k8s/06-observability/dashboards/

# Port-forward Grafana (http://localhost:3000), Prometheus (http://localhost:9090), and Alertmanager (http://localhost:9093)
kubectl port-forward -n observability svc/kube-prometheus-stack-grafana 3000:80 &
kubectl port-forward -n observability svc/kube-prometheus-stack-prometheus 9090:9090 &
kubectl port-forward -n observability svc/kube-prometheus-stack-alertmanager 9093:9093 &
```

*(Optional)* Once `kube-prometheus-stack` installs the `PodMonitor` CRD, uncomment `monitoring.enablePodMonitor: true` in `k8s/03-data-tier/postgres-cnpg/cluster.yaml` and re-apply to scrape PostgreSQL metrics on port `9187`.

### Phase 7: Resilience, Load Testing & Chaos Engineering (`k8s/07-resilience/`)

```bash
# 1. Apply HPAs and PDBs
kubectl apply -f k8s/07-resilience/hpa/ \
  -f k8s/07-resilience/hpa-retail-apps.yaml \
  -f k8s/07-resilience/pdb/retail-pdbs.yaml

# 2. Install Chaos Mesh (containerd runtime)
helm repo add chaos-mesh https://charts.chaos-mesh.org
helm repo update chaos-mesh
helm upgrade --install chaos-mesh chaos-mesh/chaos-mesh \
  --namespace chaos-testing \
  -f k8s/07-resilience/chaos/chaos-mesh-values.yaml \
  --wait

# 3. Run k6 load test in retail-app to exercise HPAs (Job: retail-store-k6-loadtest)
kubectl apply -f k8s/07-resilience/load-test/k6-script-configmap.yaml \
  -f k8s/07-resilience/load-test/k6-job.yaml
kubectl get hpa -n retail-app -w

# 4. Run Chaos Mesh fault injection drills & access Chaos Dashboard (clean up CRs immediately after)
kubectl apply -f k8s/07-resilience/chaos/pod-kill-catalog.yaml \
  -f k8s/07-resilience/chaos/network-delay-orders.yaml
kubectl get podchaos,networkchaos -n chaos-testing
kubectl -n chaos-testing create token chaos-dashboard --duration=4h
kubectl -n chaos-testing port-forward svc/chaos-dashboard 2333:2333 &
kubectl delete -f k8s/07-resilience/chaos/pod-kill-catalog.yaml \
  -f k8s/07-resilience/chaos/network-delay-orders.yaml --ignore-not-found
```

---

## Security & Verification Highlights

* **Hardened Containers:** Every application pod runs with `automountServiceAccountToken: false`, `runAsNonRoot: true`, `allowPrivilegeEscalation: false`, `readOnlyRootFilesystem: true` (backed by memory `emptyDir` at `/tmp`), and `capabilities.drop: ["ALL"]`.
* **Stateful Zero-Trust Policies:** `NetworkPolicy` evaluates post-DNAT container ports (`8080`, `3306`, `5432`, `5672`, `6379`, `8000`). Both source `Egress` and destination `Ingress` are explicitly defined across `00`–`06` policies (including `carts-dynamodb-init`, `k6-load-test`, CNPG, RabbitMQ, Prometheus, and Kong), while return traffic is handled automatically by Cilium's stateful connection tracking.
* **Live Verification with `netshoot-debug`:** Deploy `k8s/04-app-tier/debug/netshoot-pod.yaml` to verify that unauthorized pods in `retail-app` are blocked from reaching `retail-data` and backend services, and that `debug-sa` can query `pods` but receives `403 Forbidden` on `secrets`. Delete the pod after testing to free namespace quota.

---

## Key Engineering Decisions & Gotchas

* **Cilium `policyCIDRMatchMode: [nodes]`:** Required in `k8s/01-cluster-addons/cni/cilium-values.yaml` so standard Kubernetes `NetworkPolicy` `ipBlock` egress rules (`10.0.0.0/16`) match the control-plane host IP (`k8s-cp-1`) when `orders-postgres`, `orders-rabbitmq`, or `netshoot-debug` connect to `kube-apiserver`.
* **IMDSv2 Hop Limit `3` & `ebs-csi-node` `hostNetwork: true`:** Pod traffic routed across Cilium's veth/eBPF path consumes an extra hop reaching EC2 IMDSv2 (`169.254.169.254`), causing `imds_hop_limit = 2` to fail for containerized CSI pods. `00-infra/terraform/variables.tf` sets `imds_hop_limit = 3` (for `ebs-csi-controller`), and `k8s/01-cluster-addons/storage/ebs-csi-values.yaml` enables `node.hostNetwork: true` (for `ebs-csi-node`).
* **`cert-manager` Required Before RabbitMQ Operator:** `cluster-operator.yml` creates `cert-manager.io/v1` `Certificate` and `Issuer` manifests for its webhook server, so `cert-manager` must be installed before running `install-operators.sh`.
* **MySQL `subPath: mysql` on AWS EBS:** Newly formatted `ext4` EBS volumes contain a `lost+found` directory that causes `mysqld --initialize` to abort if mounted directly at `/var/lib/mysql`. Mounting with `subPath: mysql` avoids initialization failure.
* **Redis Alpine UID/GID (`999:1000`):** Unlike Debian-based images (`999:999`), `redis:8.12.1-alpine` assigns GID `1000` to the `redis` user. Matching `fsGroup: 1000` prevents AOF write permission errors on EBS.
* **DynamoDB Local `-sharedDb` & One-Shot Table Init Job:** Running DynamoDB Local with `-jar DynamoDBLocal.jar -sharedDb -dbPath /home/dynamodblocal/data` persists data to EBS across restarts and shares one SQLite database across all `carts` replicas. `carts-config` keeps `RETAIL_CART_PERSISTENCE_DYNAMODB_CREATE_TABLE: "false"` so scale-out pods do not recreate/wipe the `Items` table; `k8s/03-data-tier/dynamodb/init-table-job.yaml` creates `Items` (with GSI `idx_global_customerId`) once.
* **CloudNativePG & RabbitMQ Operator Secrets:** CloudNativePG requires `type: kubernetes.io/basic-auth` with `username` matching `initdb.owner` (`orders_user`). RabbitMQ Cluster Operator requires `orders-rabbitmq-default-user` (including `default_user.conf`) to exist **before** applying `RabbitmqCluster` so it adopts custom credentials instead of generating random ones.
* **Soft `podAntiAffinity` for HPA Scaling:** App Deployments use `preferredDuringSchedulingIgnoredDuringExecution` rather than `required` so baseline replicas split across `k8s-worker-1` and `k8s-worker-2` while still allowing HPAs to scale to 3 replicas during `k6` load tests.
* **Single-Replica `retail-data` PDBs:** Setting `minAvailable: 1` on single-instance databases in `k8s/07-resilience/pdb/retail-pdbs.yaml` intentionally blocks `kubectl drain k8s-worker-3` evictions to demonstrate PDB protection; scale replicas up or remove the PDB before draining the database node.

---

## Cleanup & Teardown

```bash
# 1. Remove Chaos experiments, load tests, and resilience configs
kubectl delete -f k8s/07-resilience/chaos/pod-kill-catalog.yaml \
  -f k8s/07-resilience/chaos/network-delay-orders.yaml --ignore-not-found
kubectl delete -f k8s/07-resilience/load-test/ --ignore-not-found
kubectl delete -f k8s/07-resilience/hpa/ \
  -f k8s/07-resilience/hpa-retail-apps.yaml \
  -f k8s/07-resilience/pdb/ --ignore-not-found

# 2. Uninstall Helm releases
helm uninstall chaos-mesh -n chaos-testing
helm uninstall kube-prometheus-stack -n observability

# 3. Delete application, gateway, and data tier manifests (keep foundation namespaces until PVCs are deleted)
kubectl delete -f k8s/05-gateway-api/ --ignore-not-found
kubectl delete -f k8s/04-app-tier/network-policies/ --ignore-not-found
kubectl delete -f k8s/04-app-tier/ --recursive --ignore-not-found
kubectl delete -f k8s/03-data-tier/ --recursive --ignore-not-found

# 4. Delete retained PVCs while namespaces & EBS CSI Driver are still running, and verify AWS EBS volumes clear
kubectl delete pvc --all -n retail-data --ignore-not-found
kubectl delete pvc --all -n observability --ignore-not-found
kubectl get pv

# 5. Delete foundation namespaces & RBAC
kubectl delete -f k8s/02-foundation/ --ignore-not-found

# 6. Destroy AWS infrastructure (NLB, EC2 nodes, VPC)
terraform -chdir=00-infra/terraform destroy
```