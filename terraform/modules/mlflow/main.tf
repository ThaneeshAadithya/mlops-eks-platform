# ─────────────────────────────────────────────────────────────
# MLflow Module — Experiment Tracking + Model Registry
# Backend: RDS PostgreSQL | Artifact store: S3
# ─────────────────────────────────────────────────────────────

locals {
  bucket_name = "mlflow-artifacts-${var.env}-${data.aws_caller_identity.current.account_id}"
}

# S3 — artifact storage (models, metrics, plots)
resource "aws_s3_bucket" "mlflow_artifacts" {
  bucket = local.bucket_name
  tags   = var.common_tags
}

resource "aws_s3_bucket_versioning" "mlflow" {
  bucket = aws_s3_bucket.mlflow_artifacts.id
  versioning_configuration { status = "Enabled" }
}

resource "aws_s3_bucket_server_side_encryption_configuration" "mlflow" {
  bucket = aws_s3_bucket.mlflow_artifacts.id
  rule {
    apply_server_side_encryption_by_default { sse_algorithm = "AES256" }
  }
}

resource "aws_s3_bucket_lifecycle_configuration" "mlflow" {
  bucket = aws_s3_bucket.mlflow_artifacts.id
  rule {
    id     = "archive-old-artifacts"
    status = "Enabled"
    filter { prefix = "artifacts/" }
    transition { days = 30;  storage_class = "STANDARD_IA" }
    transition { days = 90;  storage_class = "GLACIER" }
  }
}

# RDS PostgreSQL — MLflow backend store
resource "aws_db_instance" "mlflow" {
  identifier        = "mlflow-${var.env}"
  engine            = "postgres"
  engine_version    = "16.2"
  instance_class    = var.env == "prod" ? "db.t4g.medium" : "db.t4g.small"
  allocated_storage = 50
  storage_type      = "gp3"
  storage_encrypted = true
  db_name           = "mlflow"
  username          = "mlflow"
  password          = random_password.mlflow_db.result

  db_subnet_group_name   = var.db_subnet_group_name
  vpc_security_group_ids = [aws_security_group.mlflow_db.id]
  publicly_accessible    = false
  backup_retention_period = 7
  skip_final_snapshot     = var.env != "prod"
  deletion_protection     = var.env == "prod"
  tags                    = var.common_tags
}

resource "random_password" "mlflow_db" {
  length  = 24
  special = false
}

# Secrets Manager — store DB credentials
resource "aws_secretsmanager_secret" "mlflow_db" {
  name = "/${var.env}/mlflow/db-credentials"
  tags = var.common_tags
}

resource "aws_secretsmanager_secret_version" "mlflow_db" {
  secret_id = aws_secretsmanager_secret.mlflow_db.id
  secret_string = jsonencode({
    username = aws_db_instance.mlflow.username
    password = random_password.mlflow_db.result
    host     = aws_db_instance.mlflow.address
    port     = 5432
    dbname   = "mlflow"
  })
}

# IRSA — MLflow pod accesses S3 + Secrets Manager via IAM role
resource "aws_iam_role" "mlflow" {
  name = "mlflow-irsa-${var.env}"
  assume_role_policy = jsonencode({
    Version = "2012-10-17"
    Statement = [{
      Action = "sts:AssumeRoleWithWebIdentity"
      Effect = "Allow"
      Principal = { Federated = var.oidc_provider_arn }
      Condition = {
        StringEquals = {
          "${var.oidc_issuer}:sub" = "system:serviceaccount:mlflow:mlflow-server"
          "${var.oidc_issuer}:aud" = "sts.amazonaws.com"
        }
      }
    }]
  })
}

resource "aws_iam_role_policy" "mlflow_s3" {
  name = "mlflow-s3-secrets"
  role = aws_iam_role.mlflow.id
  policy = jsonencode({
    Version = "2012-10-17"
    Statement = [
      {
        Effect   = "Allow"
        Action   = ["s3:GetObject", "s3:PutObject", "s3:DeleteObject", "s3:ListBucket"]
        Resource = [aws_s3_bucket.mlflow_artifacts.arn, "${aws_s3_bucket.mlflow_artifacts.arn}/*"]
      },
      {
        Effect   = "Allow"
        Action   = ["secretsmanager:GetSecretValue"]
        Resource = aws_secretsmanager_secret.mlflow_db.arn
      }
    ]
  })
}

# Security group for MLflow → RDS
resource "aws_security_group" "mlflow_db" {
  name        = "mlflow-db-${var.env}"
  description = "MLflow DB access from EKS"
  vpc_id      = var.vpc_id

  ingress {
    from_port   = 5432
    to_port     = 5432
    protocol    = "tcp"
    cidr_blocks = [var.vpc_cidr]
    description = "PostgreSQL from EKS"
  }
  egress {
    from_port   = 0
    to_port     = 0
    protocol    = "-1"
    cidr_blocks = ["0.0.0.0/0"]
  }
  tags = var.common_tags
}

# MLflow Helm chart
resource "helm_release" "mlflow" {
  name             = "mlflow"
  repository       = "https://community-charts.github.io/helm-charts"
  chart            = "mlflow"
  version          = "0.7.19"
  namespace        = "mlflow"
  create_namespace = true
  wait             = true
  timeout          = 180

  values = [yamlencode({
    backendStore = {
      databaseMigration = true
      postgres = {
        enabled  = true
        host     = aws_db_instance.mlflow.address
        port     = 5432
        database = "mlflow"
        user     = "mlflow"
        password = random_password.mlflow_db.result
      }
    }
    artifactRoot = {
      s3 = {
        enabled = true
        bucket  = aws_s3_bucket.mlflow_artifacts.bucket
        path    = "artifacts"
      }
    }
    serviceAccount = {
      create = true
      name   = "mlflow-server"
      annotations = { "eks.amazonaws.com/role-arn" = aws_iam_role.mlflow.arn }
    }
    resources = {
      requests = { cpu = "250m", memory = "512Mi" }
      limits   = { cpu = "1",    memory = "1Gi"   }
    }
    ingress = {
      enabled = true
      annotations = {
        "kubernetes.io/ingress.class"           = "alb"
        "alb.ingress.kubernetes.io/scheme"      = "internal"
        "alb.ingress.kubernetes.io/target-type" = "ip"
      }
      hosts = [{ host = "mlflow.internal.${var.domain}", paths = [{ path = "/" }] }]
    }
  })]
}

data "aws_caller_identity" "current" {}
