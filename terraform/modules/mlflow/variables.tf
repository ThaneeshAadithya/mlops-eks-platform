variable "env"                  { type = string }
variable "vpc_id"               { type = string }
variable "vpc_cidr"             { type = string }
variable "db_subnet_group_name" { type = string }
variable "oidc_provider_arn"    { type = string }
variable "oidc_issuer"          { type = string }
variable "domain"               { type = string  default = "internal.example.com" }
variable "common_tags"          { type = map(string) default = {} }

output "artifact_bucket"        { value = aws_s3_bucket.mlflow_artifacts.bucket }
output "mlflow_role_arn"        { value = aws_iam_role.mlflow.arn }
output "mlflow_db_endpoint"     { value = aws_db_instance.mlflow.address }
