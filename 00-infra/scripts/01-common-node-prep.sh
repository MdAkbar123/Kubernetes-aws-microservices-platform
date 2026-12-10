#!/usr/bin/env bash
set -euo pipefail

# ------------------------------------------------------------------------------
# Prepare an Ubuntu 24.04 (ARM64/AMD64) EC2 node for Kubernetes via kubeadm.
# Run as root on k8s-cp-1 and k8s-worker-{1,2,3}.
# Optional env override: K8S_VERSION=v1.37
# ------------------------------------------------------------------------------

K8S_VERSION="${K8S_VERSION:-v1.37}"
export DEBIAN_FRONTEND=noninteractive

if [[ "${EUID}" -ne 0 ]]; then
  echo "ERROR: Please run this script as root (e.g., sudo $0)." >&2
  exit 1
fi

echo "==> [1/6] Node architecture & OS check ($(uname -m))"
grep -E '^(PRETTY_NAME|VERSION_ID)=' /etc/os-release || true

echo "==> [2/6] Disabling swap immediately and persistently"
swapoff -a
sed -i.bak -E '/^[[:space:]]*[^#].*[[:space:]]swap[[:space:]]/ s/^/#/' /etc/fstab

echo "==> [3/6] Loading kernel modules and applying Kubernetes sysctl parameters"
cat <<'EOF' > /etc/modules-load.d/k8s.conf
overlay
br_netfilter
EOF

modprobe overlay
modprobe br_netfilter

cat <<'EOF' > /etc/sysctl.d/99-kubernetes-cri.conf
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF

sysctl --system >/dev/null

echo "==> [4/6] Installing containerd and enabling SystemdCgroup"
apt-get -o DPkg::Lock::Timeout=180 update -y
apt-get -o DPkg::Lock::Timeout=180 install -y apt-transport-https ca-certificates curl gpg jq containerd

mkdir -p /etc/containerd
if [[ ! -f /etc/containerd/config.toml ]] || ! grep -q 'SystemdCgroup = true' /etc/containerd/config.toml; then
  containerd config default > /etc/containerd/config.toml
  sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml

  if ! grep -q 'SystemdCgroup = true' /etc/containerd/config.toml; then
    echo "ERROR: Failed to enable SystemdCgroup = true in /etc/containerd/config.toml." >&2
    exit 1
  fi

  systemctl restart containerd
fi

systemctl enable --now containerd

echo "==> [5/6] Configuring pkgs.k8s.io repository (${K8S_VERSION}) and installing Kubernetes packages"
mkdir -p -m 0755 /etc/apt/keyrings
curl -fsSL "https://pkgs.k8s.io/core:/stable:/${K8S_VERSION}/deb/Release.key" \
  | gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
chmod 0644 /etc/apt/keyrings/kubernetes-apt-keyring.gpg

echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/${K8S_VERSION}/deb/ /" \
  > /etc/apt/sources.list.d/kubernetes.list

apt-get -o DPkg::Lock::Timeout=180 update -y
apt-get -o DPkg::Lock::Timeout=180 install -y --allow-change-held-packages kubelet kubeadm kubectl
apt-mark hold kubelet kubeadm kubectl

echo "==> [6/6] Enabling kubelet service"
systemctl enable kubelet

echo "SUCCESS: Node preparation complete for Kubernetes ${K8S_VERSION} ($(hostname -s))."
