# ─────────────────────────────────────────────────────────────
# Dev Environment — CPU-only, minimal cost
# GPU workloads use time-sliced CPU for local testing
# ─────────────────────────────────────────────────────────────

terraform {
  required_version = ">= 1.7"
  required_providers {
    aws        = { source = "hashicorp/aws",        version = "~> 5.40" }
    helm       = { source = "hashicorp/helm",       version = "~> 2.12" }
    kubernetes = { source = "hashicorp/kubernetes", version = "~> 2.27" }
    random     = { source = "hashicorp/random",     version = "~> 3.6"  }
  }
  backend "s3" { encrypt = true }
}

provider "aws" {
  region = "us-east-1"
  default_tags { tags = local.common_tags }
}

locals {
  env          = "dev"
  cluster_name = "mlops-platform-dev"
  common_tags  = {
    env         = "dev"
    managed-by  = "terraform"
    team        = "platform"
    cost-center = "ai-platform"
  }
}

# MLflow — dev uses smaller RDS instance
module "mlflow" {
  source               = "../../modules/mlflow"
  env                  = local.env
  vpc_id               = data.aws_vpc.main.id
  vpc_cidr             = data.aws_vpc.main.cidr_block
  db_subnet_group_name = data.aws_db_subnet_group.main.name
  oidc_provider_arn    = data.aws_ssm_parameter.oidc_arn.value
  oidc_issuer          = data.aws_ssm_parameter.oidc_issuer.value
  common_tags          = local.common_tags
}

# S3 buckets — dev uses separate buckets from prod
resource "aws_s3_bucket" "ml_models_dev" {
  bucket = "ml-models-dev-${data.aws_caller_identity.current.account_id}"
  tags   = local.common_tags
}

resource "aws_s3_bucket" "ml_checkpoints_dev" {
  bucket = "ml-checkpoints-dev-${data.aws_caller_identity.current.account_id}"
  tags   = local.common_tags
}

data "aws_caller_identity" "current" {}
data "aws_vpc" "main" { tags = { Name = local.cluster_name } }
data "aws_db_subnet_group" "main" { name = "${local.cluster_name}-db" }
data "aws_ssm_parameter" "oidc_arn"    { name = "/${local.env}/eks/oidc-provider-arn" }
data "aws_ssm_parameter" "oidc_issuer" { name = "/${local.env}/eks/oidc-issuer" }
