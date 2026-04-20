# ─────────────────────────────────────────────────────────────
# GPU NodePool Module — Karpenter
# Provisions g5 (inference) and p3/p4 (training) GPU instances
# Inference: On-demand (stable latency)
# Training:  Spot (batch, with S3 checkpointing)
# ─────────────────────────────────────────────────────────────

# NVIDIA GPU Operator — auto-installs drivers on every GPU node
resource "helm_release" "gpu_operator" {
  name             = "gpu-operator"
  repository       = "https://helm.ngc.nvidia.com/nvidia"
  chart            = "gpu-operator"
  version          = "v24.3.0"
  namespace        = "gpu-operator"
  create_namespace = true
  wait             = true
  timeout          = 300

  set { name = "driver.enabled";       value = "true" }
  set { name = "toolkit.enabled";      value = "true" }
  set { name = "devicePlugin.enabled"; value = "true" }

  # Time-slicing: share one GPU across multiple small model pods
  set { name = "devicePlugin.config.name"; value = "time-slicing-config" }
}

# Time-slicing config — 4 pods share each GPU (for small/medium models)
resource "kubernetes_config_map" "gpu_time_slicing" {
  metadata {
    name      = "time-slicing-config"
    namespace = "gpu-operator"
  }
  data = {
    "any" = yamlencode({
      version = "v1"
      flags   = { migStrategy = "none" }
      sharing = {
        timeSlicing = {
          resources = [{ name = "nvidia.com/gpu", replicas = 4 }]
        }
      }
    })
  }
  depends_on = [helm_release.gpu_operator]
}

# Karpenter NodePool — GPU Inference (On-demand, stable)
resource "kubectl_manifest" "inference_nodepool" {
  yaml_body = <<-YAML
    apiVersion: karpenter.sh/v1
    kind: NodePool
    metadata:
      name: gpu-inference
    spec:
      template:
        metadata:
          labels:
            workload-type: gpu-inference
        spec:
          requirements:
            - key: "karpenter.k8s.aws/instance-family"
              operator: In
              values: ["g5", "g4dn"]
            - key: "karpenter.k8s.aws/instance-size"
              operator: In
              values: ["xlarge", "2xlarge", "4xlarge", "12xlarge"]
            - key: "karpenter.sh/capacity-type"
              operator: In
              values: ["on-demand"]
            - key: "kubernetes.io/arch"
              operator: In
              values: ["amd64"]
          nodeClassRef:
            group: karpenter.k8s.aws
            kind: EC2NodeClass
            name: gpu-nodeclass
          expireAfter: 720h
          taints:
            - key: nvidia.com/gpu
              value: "true"
              effect: NoSchedule
      limits:
        cpu: "512"
        memory: "2000Gi"
        nvidia.com/gpu: "32"
      disruption:
        consolidationPolicy: WhenEmpty
        consolidateAfter: 10m
  YAML
}

# Karpenter NodePool — GPU Training (Spot, batch workloads)
resource "kubectl_manifest" "training_nodepool" {
  yaml_body = <<-YAML
    apiVersion: karpenter.sh/v1
    kind: NodePool
    metadata:
      name: gpu-training
    spec:
      template:
        metadata:
          labels:
            workload-type: gpu-training
        spec:
          requirements:
            - key: "karpenter.k8s.aws/instance-family"
              operator: In
              values: ["p3", "p4d", "g5"]
            - key: "karpenter.sh/capacity-type"
              operator: In
              values: ["spot"]
            - key: "kubernetes.io/arch"
              operator: In
              values: ["amd64"]
          nodeClassRef:
            group: karpenter.k8s.aws
            kind: EC2NodeClass
            name: gpu-nodeclass
          expireAfter: 168h
          taints:
            - key: workload-type
              value: training
              effect: NoSchedule
      limits:
        cpu: "256"
        memory: "1000Gi"
        nvidia.com/gpu: "64"
      disruption:
        consolidationPolicy: WhenEmpty
        consolidateAfter: 30m
  YAML
}

# EC2NodeClass — GPU-specific AWS config
resource "kubectl_manifest" "gpu_nodeclass" {
  yaml_body = <<-YAML
    apiVersion: karpenter.k8s.aws/v1
    kind: EC2NodeClass
    metadata:
      name: gpu-nodeclass
    spec:
      amiFamily: AL2
      role: "${var.karpenter_node_role}"
      subnetSelectorTerms:
        - tags:
            karpenter.sh/discovery: "${var.cluster_name}"
      securityGroupSelectorTerms:
        - tags:
            karpenter.sh/discovery: "${var.cluster_name}"
      metadataOptions:
        httpEndpoint: enabled
        httpTokens: required
        httpPutResponseHopLimit: 1
      blockDeviceMappings:
        - deviceName: /dev/xvda
          ebs:
            volumeSize: 200Gi
            volumeType: gp3
            iops: 6000
            throughput: 500
            encrypted: true
            deleteOnTermination: true
      tags:
        managed-by: karpenter
        workload: gpu
        env: "${var.env}"
  YAML
}
