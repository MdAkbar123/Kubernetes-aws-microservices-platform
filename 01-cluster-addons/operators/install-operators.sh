#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

echo "==> 1. Installing Kubernetes Gateway API Standard CRDs (v1.5.1)..."
kubectl apply -f https://github.com/kubernetes-sigs/gateway-api/releases/download/v1.5.1/standard-install.yaml

echo "==> 2. Installing Kong Ingress Controller + Gateway in kong-system..."
helm repo add kong https://charts.konghq.com
helm repo update kong
helm upgrade --install kong kong/ingress \
  --namespace kong-system \
  --create-namespace \
  -f "${SCRIPT_DIR}/kong-helm-values.yaml" \
  --wait

echo "==> 3. Installing CloudNativePG Operator in cnpg-system..."
helm repo add cnpg https://cloudnative-pg.github.io/charts
helm repo update cnpg
helm upgrade --install cnpg cnpg/cloudnative-pg \
  --namespace cnpg-system \
  --create-namespace \
  --wait

echo "==> 4. Installing RabbitMQ Cluster Operator in rabbitmq-system..."
kubectl apply -f "https://github.com/rabbitmq/cluster-operator/releases/latest/download/cluster-operator.yml"
kubectl -n rabbitmq-system rollout status deployment/rabbitmq-cluster-operator

echo "==> Verifying registered CRDs..."
kubectl get crd | grep -E "gateway\.networking\.k8s\.io|konghq\.com|postgresql\.cnpg\.io|rabbitmq\.com"