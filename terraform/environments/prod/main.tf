# ─────────────────────────────────────────────────────────────
# Production Environment — AI/MLOps Platform
# Extends aws-eks-platform-blueprint with GPU workloads
# ─────────────────────────────────────────────────────────────

terraform {
  required_version = ">= 1.7"
  required_providers {
    aws        = { source = "hashicorp/aws",           version = "~> 5.40" }
    helm       = { source = "hashicorp/helm",          version = "~> 2.12" }
    kubernetes = { source = "hashicorp/kubernetes",    version = "~> 2.27" }
    kubectl    = { source = "gavinbunney/kubectl",     version = "~> 1.14" }
    random     = { source = "hashicorp/random",        version = "~> 3.6"  }
  }
  backend "s3" { encrypt = true }
}

provider "aws" {
  region = "us-east-1"
  default_tags { tags = local.common_tags }
}

locals {
  env          = "prod"
  cluster_name = "mlops-platform-prod"
  common_tags  = {
    env         = "prod"
    managed-by  = "terraform"
    team        = "platform"
    cost-center = "ai-platform"
  }
}

# ── GPU NodePools ──────────────────────────────────────────────
module "gpu_nodepool" {
  source               = "../../modules/gpu-nodepool"
  cluster_name         = local.cluster_name
  env                  = local.env
  karpenter_node_role  = "KarpenterNodeRole-${local.cluster_name}"
  common_tags          = local.common_tags
}

# ── MLflow — experiment tracking + model registry ─────────────
module "mlflow" {
  source               = "../../modules/mlflow"
  env                  = local.env
  vpc_id               = data.aws_vpc.main.id
  vpc_cidr             = data.aws_vpc.main.cidr_block
  db_subnet_group_name = data.aws_db_subnet_group.main.name
  oidc_provider_arn    = data.aws_ssm_parameter.oidc_arn.value
  oidc_issuer          = data.aws_ssm_parameter.oidc_issuer.value
  domain               = "internal.mycompany.com"
  common_tags          = local.common_tags
}

# ── S3 buckets for ML artifacts ────────────────────────────────
resource "aws_s3_bucket" "ml_models" {
  bucket = "ml-models-prod-${data.aws_caller_identity.current.account_id}"
  tags   = local.common_tags
}

resource "aws_s3_bucket" "ml_data" {
  bucket = "ml-data-prod-${data.aws_caller_identity.current.account_id}"
  tags   = local.common_tags
}

resource "aws_s3_bucket" "ml_checkpoints" {
  bucket = "ml-checkpoints-prod-${data.aws_caller_identity.current.account_id}"
  tags   = local.common_tags
}

resource "aws_s3_bucket_versioning" "ml_models" {
  bucket = aws_s3_bucket.ml_models.id
  versioning_configuration { status = "Enabled" }
}

# ── ECR — model serving images ─────────────────────────────────
resource "aws_ecr_repository" "model_images" {
  for_each = toset(["fraud-transformer", "recommendation-engine", "vllm-custom"])
  name                 = each.key
  image_tag_mutability = "IMMUTABLE"
  image_scanning_configuration { scan_on_push = true }
  tags = local.common_tags
}

# ── Data sources ───────────────────────────────────────────────
data "aws_caller_identity" "current" {}
data "aws_vpc" "main" { tags = { Name = local.cluster_name } }
data "aws_db_subnet_group" "main" { name = "${local.cluster_name}-db" }
data "aws_ssm_parameter" "oidc_arn"    { name = "/${local.env}/eks/oidc-provider-arn" }
data "aws_ssm_parameter" "oidc_issuer" { name = "/${local.env}/eks/oidc-issuer" }
