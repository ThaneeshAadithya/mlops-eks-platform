#!/usr/bin/env bash
# bootstrap-mlflow.sh — Install MLflow tracking server
# Usage: ./scripts/bootstrap-mlflow.sh --env dev
set -euo pipefail

ENV=""
while [[ $# -gt 0 ]]; do
  case $1 in --env) ENV="$2"; shift 2 ;; *) echo "Unknown: $1"; exit 1 ;; esac
done
[[ -z "$ENV" ]] && { echo "Usage: $0 --env <dev|staging|prod>"; exit 1; }

echo "Bootstrapping MLflow for env: ${ENV}"

helm repo add community-charts https://community-charts.github.io/helm-charts
helm repo update

kubectl create namespace mlflow --dry-run=client -o yaml | kubectl apply -f -

SECRET=$(aws secretsmanager get-secret-value \
  --secret-id "/${ENV}/mlflow/db-credentials" \
  --query SecretString --output text)

DB_HOST=$(echo "$SECRET" | python3 -c "import sys,json; print(json.load(sys.stdin)['host'])")
DB_PASS=$(echo "$SECRET" | python3 -c "import sys,json; print(json.load(sys.stdin)['password'])")
S3_BUCKET="mlflow-artifacts-${ENV}-$(aws sts get-caller-identity --query Account --output text)"

helm upgrade --install mlflow community-charts/mlflow \
  --namespace mlflow \
  --set backendStore.postgres.enabled=true \
  --set backendStore.postgres.host="${DB_HOST}" \
  --set backendStore.postgres.database=mlflow \
  --set backendStore.postgres.user=mlflow \
  --set backendStore.postgres.password="${DB_PASS}" \
  --set artifactRoot.s3.enabled=true \
  --set artifactRoot.s3.bucket="${S3_BUCKET}" \
  --wait --timeout=180s

echo "MLflow ready!"
echo ""
echo "Access MLflow UI:"
echo "  kubectl -n mlflow port-forward svc/mlflow 5000:5000"
echo "  Open: http://localhost:5000"
