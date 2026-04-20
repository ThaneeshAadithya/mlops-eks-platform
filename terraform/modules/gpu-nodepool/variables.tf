variable "cluster_name"         { type = string }
variable "env"                   { type = string }
variable "karpenter_node_role"   { type = string }
variable "common_tags"           { type = map(string) default = {} }

output "inference_nodepool_name" { value = "gpu-inference" }
output "training_nodepool_name"  { value = "gpu-training" }
