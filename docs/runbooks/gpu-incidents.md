# 🚨 GPU OOM Runbook

**The key problem:** GPU OOM is silent. Unlike CPU OOM where Kubernetes kills the pod cleanly,
GPU OOM crashes the CUDA process inside the container. The pod stays `Running`.
The readiness probe passes. Requests just fail with cryptic errors.

---

## Symptoms

- Inference endpoint returning 500 errors
- `kubectl get pods` shows pod as `Running` and `Ready`
- Logs contain: `CUDA out of memory` or `RuntimeError: CUDA error`
- `nvidia-smi` on the node shows GPU memory at 100%

## Step 1 — Identify the affected pod

```bash
kubectl -n llm-serving get pods -o wide
kubectl -n llm-serving logs <pod-name> --tail=200 | grep -iE "cuda|oom|memory|error"
```

## Step 2 — Check GPU memory on the node

```bash
kubectl debug node/<node-name> -it --image=ubuntu -- bash
# Inside the debug pod:
nvidia-smi
```

## Step 3 — Immediate fix

```bash
# Delete the pod — Kubernetes restarts it with fresh GPU memory
# Traffic routes to other healthy replicas during restart
kubectl -n llm-serving delete pod <pod-name>
```

## Step 4 — Root cause

Check `--gpu-memory-utilization` in the vLLM deployment.
Should be 0.85 (15% headroom), not 0.90 or higher.

```bash
kubectl -n llm-serving get deployment llama3-8b -o yaml | grep gpu-memory
```

If set too high:
```bash
kubectl -n llm-serving set env deployment/llama3-8b \
  VLLM_GPU_MEMORY_UTILIZATION=0.85
```

## Prevention

- Always set `--gpu-memory-utilization=0.85` — never 0.90+
- Alert at 85% GPU memory (see `observability/alerts/ai-platform-alerts.yaml`)
- Use `minReplicas: 2` — one OOM doesn't take down the entire serving pool

---

# ⚡ Spot Interruption Recovery Runbook

Training on Spot saves 60-70% but Spot can be interrupted with 2 minutes notice.
With S3 checkpointing, you lose at most N steps — not the entire run.

---

## How checkpointing protects training

```
Training loop starts on Spot GPU node
  → Every 500 steps: save checkpoint to S3
  → Spot interruption received (2-min warning)
  → Karpenter provisions new Spot node (or falls back to on-demand)
  → Training job restarts from last S3 checkpoint
  → Loss: < 500 steps (~minutes, not hours)
```

## Step 1 — Confirm Spot interruption

```bash
kubectl -n kubeflow get pods | grep -iE "evict|failed|terminating"
kubectl -n kubeflow describe pod <training-pod> | grep -A5 "Events"
# Look for: "Spot instance interruption notice received"
```

## Step 2 — Check last checkpoint in S3

```bash
aws s3 ls s3://ml-checkpoints-prod/<job-name>/ --recursive \
  | sort | tail -5
# Note the latest checkpoint step number
```

## Step 3 — Restart from checkpoint

```bash
# If using Kubeflow with retryLimit > 0, it restarts automatically.
# Check retry status:
kubectl -n kubeflow get experiment <experiment-name>

# Manual restart if needed:
kubectl -n kubeflow create job <job-name>-retry \
  --from=job/<original-job-name>
```

## Step 4 — Monitor recovery

```bash
kubectl -n kubeflow logs -f <new-pod-name> | grep -i "checkpoint\|resuming\|step"
```

## Prevention

- Always checkpoint every 500 steps to S3 in training code
- Set `retryLimit: 3` on all Kubeflow training jobs
- Use the `gpu-training` NodePool (Spot) for batch, `gpu-inference` (on-demand) for serving
- Monitor with `TrainingSpotInterruption` alert in Alertmanager

---

# 🥶 LLM Cold Start Runbook

New LLM pods take 3-5 minutes to load model weights into GPU memory.
During this window, requests queue. If KEDA scales too aggressively, you get
a wave of slow-starting pods and user-visible timeouts.

## Prevention config

1. **Never let pool go to zero** — set `minReplicas: 2` in KEDA ScaledObject
2. **Queue burst traffic** — use an inference gateway in front of vLLM
3. **Set long readiness probe** — `initialDelaySeconds: 180` (3 min minimum)
4. **Pre-warm with cron** — KEDA cron scaler bumps replicas at 8 AM before traffic

## If cold start is causing timeouts right now

```bash
# Check how many pods are still initializing
kubectl -n llm-serving get pods | grep -v Running

# Manually scale to add warm capacity immediately
kubectl -n llm-serving scale deployment llama3-8b --replicas=4

# Watch them become ready (takes 3-5 min)
kubectl -n llm-serving get pods -w
```
