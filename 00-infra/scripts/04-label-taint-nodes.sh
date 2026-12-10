#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------------------------
# Apply workload labels and database taints to cluster nodes.
# Run from k8s-cp-1 (or any host with valid KUBECONFIG) after nodes join.
#
# Expected nodes:
#   - k8s-cp-1:     retains default node-role.kubernetes.io/control-plane:NoSchedule
#   - k8s-worker-1: label workload=general
#   - k8s-worker-2: label workload=general
#   - k8s-worker-3: label workload=database + taint workload=database:NoSchedule
# ------------------------------------------------------------------------------

CP_NODE="${CP_NODE:-k8s-cp-1}"
GENERAL_WORKERS_STR="${GENERAL_WORKERS:-k8s-worker-1 k8s-worker-2}"
DB_WORKER="${DB_WORKER:-k8s-worker-3}"

read -r -a GENERAL_WORKERS <<< "${GENERAL_WORKERS_STR}"

if ! command -v kubectl >/dev/null 2>&1; then
  echo "ERROR: kubectl is not installed or not in PATH." >&2
  exit 1
fi

echo "==> Verifying Kubernetes API connectivity and node registration..."
kubectl cluster-info >/dev/null

ALL_NODES=("${CP_NODE}" "${GENERAL_WORKERS[@]}" "${DB_WORKER}")
for node in "${ALL_NODES[@]}"; do
  for attempt in $(seq 1 20); do
    if kubectl get node "${node}" >/dev/null 2>&1; then
      break
    fi
    if [[ "${attempt}" -eq 20 ]]; then
      echo "ERROR: Node '${node}' is not registered in the cluster after 60s." >&2
      exit 1
    fi
    sleep 3
  done
done

echo "==> Labeling general application workers: ${GENERAL_WORKERS[*]}"
for node in "${GENERAL_WORKERS[@]}"; do
  kubectl label node "${node}" \
    workload=general \
    node-role.kubernetes.io/worker=worker \
    --overwrite
done

echo "==> Labeling and tainting database worker: ${DB_WORKER}"
kubectl label node "${DB_WORKER}" \
  workload=database \
  node-role.kubernetes.io/worker=worker \
  --overwrite

kubectl taint node "${DB_WORKER}" \
  workload=database:NoSchedule \
  --overwrite

echo "==> Verifying control plane taint on ${CP_NODE}"
CP_TAINTS="$(kubectl get node "${CP_NODE}" -o jsonpath='{.spec.taints[*].key}')"
if [[ "${CP_TAINTS}" != *"node-role.kubernetes.io/control-plane"* ]]; then
  echo "WARNING: ${CP_NODE} does not have node-role.kubernetes.io/control-plane taint." >&2
fi

echo ""
echo "==> Cluster Node Labels:"
kubectl get nodes --show-labels

echo ""
echo "==> Cluster Node Taints:"
kubectl get nodes -o custom-columns='NAME:.metadata.name,WORKLOAD:.metadata.labels.workload,TAINTS:.spec.taints[*].key,EFFECTS:.spec.taints[*].effect'
