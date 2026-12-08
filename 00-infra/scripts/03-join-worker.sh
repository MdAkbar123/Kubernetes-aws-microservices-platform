#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------------------------
# Join a worker node (k8s-worker-{1,2,3}) to the Kubernetes cluster.
# Run as root after 01-common-node-prep.sh has completed.
#
# Usage:
#   sudo ./03-join-worker.sh \
#     --endpoint 10.0.1.10:6443 \
#     --token abcdef.0123456789abcdef \
#     --ca-hash sha256:... \
#     [--node-name k8s-worker-1]
#
# Or set env vars: CONTROL_PLANE_ENDPOINT, KUBEADM_TOKEN, DISCOVERY_TOKEN_CA_CERT_HASH
# ------------------------------------------------------------------------------

CONTROL_PLANE_ENDPOINT="${CONTROL_PLANE_ENDPOINT:-}"
KUBEADM_TOKEN="${KUBEADM_TOKEN:-}"
DISCOVERY_TOKEN_CA_CERT_HASH="${DISCOVERY_TOKEN_CA_CERT_HASH:-}"
NODE_NAME="${NODE_NAME:-$(hostname -s)}"

usage() {
  cat <<'EOF'
Usage:
  sudo ./03-join-worker.sh --endpoint <CP_IP:6443> --token <TOKEN> --ca-hash <sha256:HASH> [--node-name <NAME>]

Options:
  --endpoint    Control plane API endpoint (e.g., 10.0.1.10:6443)
  --token       Bootstrap token printed by kubeadm init / token create
  --ca-hash     Discovery token CA cert hash (sha256:...)
  --node-name   Kubernetes Node name override (defaults to hostname -s)
  -h, --help    Show this help message
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --endpoint)
      CONTROL_PLANE_ENDPOINT="$2"
      shift 2
      ;;
    --token)
      KUBEADM_TOKEN="$2"
      shift 2
      ;;
    --ca-hash)
      DISCOVERY_TOKEN_CA_CERT_HASH="$2"
      shift 2
      ;;
    --node-name)
      NODE_NAME="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown argument: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ "${EUID}" -ne 0 ]]; then
  echo "ERROR: Please run this script as root (e.g., sudo $0)." >&2
  exit 1
fi

if [[ -f /etc/kubernetes/kubelet.conf ]]; then
  echo "INFO: /etc/kubernetes/kubelet.conf already exists; node appears joined."
  exit 0
fi

if ! systemctl is-active --quiet containerd; then
  echo "ERROR: containerd is not active. Run 01-common-node-prep.sh first." >&2
  exit 1
fi

if [[ -z "${CONTROL_PLANE_ENDPOINT}" || -z "${KUBEADM_TOKEN}" || -z "${DISCOVERY_TOKEN_CA_CERT_HASH}" ]]; then
  echo "ERROR: --endpoint, --token, and --ca-hash are required." >&2
  usage >&2
  exit 1
fi

echo "==> Joining ${NODE_NAME} to control plane ${CONTROL_PLANE_ENDPOINT}..."
kubeadm join "${CONTROL_PLANE_ENDPOINT}" \
  --token "${KUBEADM_TOKEN}" \
  --discovery-token-ca-cert-hash "${DISCOVERY_TOKEN_CA_CERT_HASH}" \
  --node-name "${NODE_NAME}"

echo "SUCCESS: Worker node ${NODE_NAME} joined the cluster."
