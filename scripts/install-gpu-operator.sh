#!/usr/bin/env bash
# install-gpu-operator.sh — Installs NVIDIA GPU Operator on EKS
# Usage: ./scripts/install-gpu-operator.sh
set -euo pipefail

echo "Installing NVIDIA GPU Operator..."

helm repo add nvidia https://helm.ngc.nvidia.com/nvidia
helm repo update

kubectl create namespace gpu-operator --dry-run=client -o yaml | kubectl apply -f -

helm upgrade --install gpu-operator nvidia/gpu-operator \
  --namespace gpu-operator \
  --version v24.3.0 \
  --set driver.enabled=true \
  --set toolkit.enabled=true \
  --set devicePlugin.enabled=true \
  --wait --timeout=300s

echo "Waiting for GPU operator pods..."
kubectl -n gpu-operator wait --for=condition=ready pod \
  -l app=gpu-operator --timeout=300s

echo "GPU Operator installed!"
echo ""
echo "Verify GPU nodes:"
echo "  kubectl get nodes -l nvidia.com/gpu=true"
echo "  kubectl describe node <gpu-node> | grep nvidia"
