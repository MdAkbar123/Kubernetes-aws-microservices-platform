#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------------------------
# Initialize the Kubernetes control plane on k8s-cp-1.
# Run as root after 01-common-node-prep.sh has completed.
# Optional env overrides:
#   POD_CIDR=10.244.0.0/16
#   SERVICE_CIDR=10.96.0.0/16
#   NODE_NAME=k8s-cp-1
#   SKIP_KUBE_PROXY=false
# ------------------------------------------------------------------------------

POD_CIDR="${POD_CIDR:-10.244.0.0/16}"
SERVICE_CIDR="${SERVICE_CIDR:-10.96.0.0/16}"
NODE_NAME="${NODE_NAME:-$(hostname -s)}"
SKIP_KUBE_PROXY="${SKIP_KUBE_PROXY:-false}"

if [[ "${EUID}" -ne 0 ]]; then
  echo "ERROR: Please run this script as root (e.g., sudo $0)." >&2
  exit 1
fi

if [[ -f /etc/kubernetes/admin.conf ]]; then
  echo "INFO: /etc/kubernetes/admin.conf already exists; control plane appears initialized."
  if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
    TARGET_HOME="$(getent passwd "${SUDO_USER}" | cut -d: -f6)"
    if [[ -n "${TARGET_HOME}" && ! -f "${TARGET_HOME}/.kube/config" ]]; then
      mkdir -p "${TARGET_HOME}/.kube"
      cp -f /etc/kubernetes/admin.conf "${TARGET_HOME}/.kube/config"
      chown -R "${SUDO_USER}:${SUDO_USER}" "${TARGET_HOME}/.kube"
      chmod 0600 "${TARGET_HOME}/.kube/config"
    fi
  fi
  exit 0
fi

if ! systemctl is-active --quiet containerd; then
  echo "ERROR: containerd is not active. Run 01-common-node-prep.sh first." >&2
  exit 1
fi

PRIVATE_IP="$(ip -4 route get 1.1.1.1 2>/dev/null | awk '{for (i=1; i<=NF; i++) if ($i=="src") {print $(i+1); exit}}')"
if [[ -z "${PRIVATE_IP}" ]]; then
  PRIVATE_IP="$(hostname -I | awk '{print $1}')"
fi

IMDS_TOKEN="$(curl -sS --max-time 2 -X PUT "http://169.254.169.254/latest/api/token" \
  -H "X-aws-ec2-metadata-token-ttl-seconds: 60" || true)"

PUBLIC_IP=""
if [[ -n "${IMDS_TOKEN}" ]]; then
  PUBLIC_IP="$(curl -sS --max-time 2 -H "X-aws-ec2-metadata-token: ${IMDS_TOKEN}" \
    "http://169.254.169.254/latest/meta-data/public-ipv4" || true)"
fi

CERT_SANS="${NODE_NAME},${PRIVATE_IP},127.0.0.1"
if [[ -n "${PUBLIC_IP}" ]]; then
  CERT_SANS="${CERT_SANS},${PUBLIC_IP}"
fi

KUBEADM_ARGS=(
  --node-name="${NODE_NAME}"
  --apiserver-advertise-address="${PRIVATE_IP}"
  --apiserver-cert-extra-sans="${CERT_SANS}"
  --pod-network-cidr="${POD_CIDR}"
  --service-cidr="${SERVICE_CIDR}"
)

if [[ "${SKIP_KUBE_PROXY}" == "true" ]]; then
  KUBEADM_ARGS+=(--skip-phases=addon/kube-proxy)
fi

echo "==> Initializing Kubernetes control plane (${NODE_NAME} @ ${PRIVATE_IP})..."
kubeadm init "${KUBEADM_ARGS[@]}"

echo "==> Configuring kubeconfig for root"
mkdir -p /root/.kube
cp -f /etc/kubernetes/admin.conf /root/.kube/config
chmod 0600 /root/.kube/config

if [[ -n "${SUDO_USER:-}" && "${SUDO_USER}" != "root" ]]; then
  TARGET_HOME="$(getent passwd "${SUDO_USER}" | cut -d: -f6)"
  if [[ -n "${TARGET_HOME}" ]]; then
    echo "==> Configuring kubeconfig for ${SUDO_USER} (${TARGET_HOME}/.kube/config)"
    mkdir -p "${TARGET_HOME}/.kube"
    cp -f /etc/kubernetes/admin.conf "${TARGET_HOME}/.kube/config"
    chown -R "${SUDO_USER}:${SUDO_USER}" "${TARGET_HOME}/.kube"
    chmod 0600 "${TARGET_HOME}/.kube/config"
  fi
fi

JOIN_CMD="$(kubeadm token create --print-join-command)"
cat <<EOF > /tmp/kubeadm-join-command.sh
#!/usr/bin/env bash
set -euo pipefail
${JOIN_CMD}
EOF
chmod 0600 /tmp/kubeadm-join-command.sh

echo ""
echo "SUCCESS: Control plane initialized."
echo "Worker join command (also saved to /tmp/kubeadm-join-command.sh):"
echo "  ${JOIN_CMD}"
echo ""
echo "Next steps:"
echo "  1. Run 03-join-worker.sh on k8s-worker-1, k8s-worker-2, and k8s-worker-3."
echo "  2. Install Cilium CNI using 01-cluster-addons/cni/cilium-values.yaml."
echo "  3. Run 04-label-taint-nodes.sh to label general workers and taint k8s-worker-3."
