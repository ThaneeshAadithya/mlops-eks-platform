# 🤖 MLOps EKS Platform

> Production-grade AI/ML Platform on AWS EKS — GPU autoscaling · LLM serving · MLflow · KServe · Kubeflow · OpenTelemetry · GitOps

[![Terraform](https://img.shields.io/badge/Terraform-1.7+-7F77DD?logo=terraform)](https://terraform.io)
[![EKS](https://img.shields.io/badge/EKS-1.29-orange?logo=amazonaws)](https://aws.amazon.com/eks)
[![Karpenter](https://img.shields.io/badge/Karpenter-1.0-blue)](https://karpenter.sh)
[![vLLM](https://img.shields.io/badge/vLLM-0.4-green)](https://github.com/vllm-project/vllm)
[![License](https://img.shields.io/badge/License-MIT-yellow)](LICENSE)

---

## 🧠 What This Is

An extension of the [aws-eks-platform-blueprint](https://github.com/ThaneeshAadithya/aws-eks-platform-blueprint) — the same GitOps, Terraform, and observability foundation, now supporting AI/ML workloads.

**The insight:** LLMs aren't magic. They're stateful, GPU-hungry services with unusual failure modes. The same platform thinking applies — Karpenter for nodes, KEDA for pods, Argo CD for deployments, OpenTelemetry for observability. The tooling is 90% identical. The failure modes are different.

---

## 🏗️ Architecture

```
┌─────────────────────────────────────────────────────────────────────┐
│                          AWS Account                                 │
│                                                                      │
│  ML Engineer → GitHub PR → GitHub Actions (train/eval/scan/push)   │
│                          → MLflow (experiment tracking)             │
│                          → Model Registry (S3 + MLflow)            │
│                          → Argo CD (GitOps deploy to KServe/vLLM)  │
│                                                                      │
│  ┌──────────────────────────────────────────────────────────────┐   │
│  │                    EKS Cluster                                │   │
│  │                                                               │   │
│  │  ┌─────────────┐  ┌──────────────┐  ┌────────────────────┐  │   │
│  │  │  CPU Pool   │  │ GPU Inference │  │   GPU Training     │  │   │
│  │  │ (Karpenter) │  │ g5 On-demand │  │   p3 Spot + ckpt   │  │   │
│  │  └─────────────┘  └──────────────┘  └────────────────────┘  │   │
│  │                                                               │   │
│  │  Serving:   KServe (sklearn/PyTorch/ONNX) · vLLM (LLMs)    │   │
│  │  Pipelines: Kubeflow · Ray (distributed training)            │   │
│  │  Tracking:  MLflow · S3 (artifacts) · ECR (model images)    │   │
│  │  Observe:   OTel → Tempo · Prometheus → Mimir · Loki        │   │
│  └──────────────────────────────────────────────────────────────┘   │
│                                                                      │
│  S3 (artifacts/checkpoints) · ECR (images) · Secrets Manager       │
└─────────────────────────────────────────────────────────────────────┘
```

---

## 📦 Repository Structure

```
mlops-eks-platform/
│
├── terraform/
│   ├── modules/
│   │   ├── gpu-nodepool/        # Karpenter GPU NodePool (g5, p3, p4)
│   │   ├── mlflow/              # MLflow server on RDS + S3
│   │   ├── kserve/              # KServe InferenceService infra
│   │   ├── vector-db/           # pgvector on Aurora / Weaviate
│   │   └── sagemaker/           # SageMaker training + endpoints
│   └── environments/
│       ├── dev/                 # CPU-only, Spot, minimal cost
│       ├── staging/             # Small GPU pool, mirrors prod
│       └── prod/                # Full GPU pools, HA, multi-AZ
│
├── k8s/
│   ├── karpenter/               # GPU NodePool + EC2NodeClass YAML
│   ├── keda/                    # ScaledObjects (SQS, Kafka, Prometheus)
│   ├── kserve/                  # InferenceService manifests
│   ├── vllm/                    # vLLM Deployment (Llama-3, Mistral)
│   ├── hpa/                     # HPA + VPA for ML workloads
│   ├── security/                # NetworkPolicies, PodDisruptionBudgets
│   └── monitoring/              # ServiceMonitors, PrometheusRules
│
├── kubeflow/
│   └── pipelines/               # Train → Eval → Register → Deploy
│
├── ray/                         # Ray cluster for distributed training
│
├── observability/
│   ├── dashboards/              # Grafana: GPU util, token cost, drift
│   ├── alerts/                  # SLO alerts, GPU OOM, Spot interruption
│   └── otel/                    # OpenTelemetry Collector config
│
├── security/
│   ├── opa/                     # OPA Gatekeeper policies for ML workloads
│   └── falco/                   # Falco rules: GPU OOM, crypto mining
│
├── chaos/                       # LitmusChaos experiments
├── docs/
│   └── runbooks/                # GPU OOM, cold start, Spot interruption
├── scripts/                     # Bootstrap: GPU operator, MLflow, ArgoCD
└── .github/workflows/           # Model CI/CD pipeline
```

---

## ⚡ Key Differences vs Standard Platform

| Concern | Standard Platform | AI Platform |
|---|---|---|
| Node scaling | Karpenter CPU pools | Karpenter + **GPU pools** (g5/p3/p4) |
| Pod scaling | HPA on CPU | HPA + **KEDA on request queue depth** |
| Deployment | Argo CD + Helm | Argo CD + **KServe / vLLM manifests** |
| Cold start | ~5 seconds | **3–5 minutes** (model weight loading) |
| OOM failure | Clean pod kill | **Silent CUDA OOM** — needs GPU alerts |
| Spot recovery | Stateless restart | **S3 checkpoint restore** |
| Observability | RED metrics | RED + **GPU util, tokens/sec, model drift** |
| Cost unit | $/hour per pod | **$/1000 tokens, cost per inference** |

---

## 🚀 Quick Start

### Prerequisites
```bash
terraform  >= 1.7
kubectl    >= 1.29
helm       >= 3.14
argocd     >= 2.10
python     >= 3.11
```

### 1. Bootstrap Terraform backend
```bash
./scripts/bootstrap-backend.sh --env dev --region us-east-1
```

### 2. Deploy infrastructure
```bash
cd terraform/environments/dev
terraform init && terraform plan -out=tfplan && terraform apply tfplan
```

### 3. Install GPU Operator
```bash
./scripts/install-gpu-operator.sh
```

### 4. Bootstrap MLflow
```bash
./scripts/bootstrap-mlflow.sh --env dev
```

### 5. Deploy a model
```bash
# Classical ML (sklearn, XGBoost, PyTorch)
kubectl apply -f k8s/kserve/sklearn-example.yaml

# LLM (Llama-3)
kubectl apply -f k8s/vllm/llama3-deployment.yaml
```

---

## 📊 Platform Metrics

| Metric | Target |
|---|---|
| GPU node provision time | < 90 seconds (Karpenter) |
| LLM inference cold start | < 5 min (pre-warmed pool) |
| GPU Spot savings | 60–70% vs on-demand |
| Model deploy time | < 10 min (GitOps) |
| Spot interruption recovery | < 15 min (checkpoint restore) |
| GPU OOM detection | < 2 min (Falco + Prometheus) |

---

## 🔗 Related

- [aws-eks-platform-blueprint](https://github.com/ThaneeshAadithya/aws-eks-platform-blueprint) — The core platform this extends
- [k8s-observability-stack](https://github.com/ThaneeshAadithya/k8s-observability-stack) — Observability foundation
- [gitops-cicd-pipeline](https://github.com/ThaneeshAadithya/gitops-cicd-pipeline) — CI/CD patterns

---

## 📄 License

MIT — see [LICENSE](LICENSE)
