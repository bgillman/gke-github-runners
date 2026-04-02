# Architecture: GKE Self-Hosted GitHub Runners with ARC

## Overview

This solution deploys self-hosted GitHub Actions runners on a private GKE Standard cluster using the [Actions Runner Controller (ARC)](https://github.com/actions/actions-runner-controller). Runners are organized into three dedicated node pools, each optimized for a different workload type. ARC autoscales runner pods in response to live job demand — down to zero for the CPU and memory pools when idle.

```
GitHub Actions
     │
     │  (webhook / long-poll via ARC listener)
     ▼
ARC Controller (arc-systems namespace)
     │
     ├── runners-standard  ──►  np-runners-standard  (e2-standard-4,  always warm)
     ├── runners-cpu       ──►  np-runners-cpu        (c2-standard-8,  scale-to-zero)
     └── runners-memory    ──►  np-runners-memory     (n2-highmem-8,   scale-to-zero)
```

---

## Repository Structure

```
gke-github-runners/
├── gke-std-private-cluster/          # Cluster provisioning and ARC setup
│   ├── config.sh.example             # Template — copy to config.sh (gitignored)
│   ├── config.sh                     # Your cluster config (gitignored)
│   ├── create-gke-cluster.sh         # Creates a zonal GKE cluster
│   ├── create-gke-regional-cluster.sh# Creates a regional GKE cluster
│   ├── ARCHITECTURE.md               # This file
│   ├── test-job.yaml                 # k8s Jobs to validate node pool routing
│   └── arc/
│       ├── config-arc.sh             # ARC/GitHub App config (gitignored)
│       ├── 01-add-node-pools.sh      # Step 1: Add runner node pools to cluster
│       ├── 02-install-arc.sh         # Step 2: Install ARC controller via Helm
│       ├── 03-deploy-runners.sh      # Step 3: Deploy runner scale sets via Helm
│       └── values/
│           ├── controller-values.yaml
│           ├── runners-standard-values.yaml
│           ├── runners-cpu-values.yaml
│           └── runners-memory-values.yaml
│
└── arc-runner-test/                  # GitHub Actions workflows for runner validation
    └── .github/workflows/
        ├── test-standard-runners.yml
        ├── test-cpu-runners.yml
        ├── test-memory-runners.yml
        └── test-all-runners.yml      # Smoke test — all three pools in parallel
```

---

## GKE Cluster

| Property | Value |
|---|---|
| Type | Standard (zonal) |
| Version | 1.35.2-gke.1269000 |
| Release channel | rapid |
| Node access | Private nodes (no external IPs) |
| Control plane | Private endpoint + Master Authorized Networks |
| Networking | Custom VPC (`vpc-02-us-central`) |
| Dataplane | Dataplane V2 (with metrics + flow observability) |
| Workload Identity | Enabled |
| Shielded nodes | Enabled |
| Monitoring | Enhanced (Pod, Deployment, HPA, cAdvisor, Kubelet, DCGM, etc.) |
| Managed Prometheus | Enabled |
| Fleet | Enrolled |

---

## Node Pools

Three dedicated runner node pools are added after cluster creation. Each pool is:

- **Tainted** `dedicated=github-runner:NoSchedule` — prevents non-runner pods from scheduling here
- **Labeled** `runner-type=<type>` — used by `nodeSelector` in runner pod templates to target the right pool
- **Autoscaled** — GKE cluster autoscaler manages node count within configured min/max bounds

| Pool | Node Label | Machine Type | vCPU | RAM | Min Nodes | Max Nodes | Use Case |
|---|---|---|---|---|---|---|---|
| `np-runners-standard` | `runner-type=standard` | e2-standard-4 | 4 | 16 GB | 1 | 10 | General CI |
| `np-runners-cpu` | `runner-type=cpu` | c2-standard-8 | 8 | 32 GB | 0 | 5 | CPU-heavy builds |
| `np-runners-memory` | `runner-type=memory` | n2-highmem-8 | 8 | 64 GB | 0 | 5 | Memory-heavy workloads |

---

## ARC Runner Scale Sets

Three ARC runner scale sets are deployed into the `arc-runners` namespace, one per node pool:

| Scale Set | Helm Release | Min Runners | Max Runners | Pool |
|---|---|---|---|---|
| `runners-standard` | `runners-standard` | 2 | 10 | np-runners-standard |
| `runners-cpu` | `runners-cpu` | 0 | 5 | np-runners-cpu |
| `runners-memory` | `runners-memory` | 0 | 5 | np-runners-memory |

**Scale-from-zero behavior (cpu/memory pools):**
1. A workflow job targeting `runs-on: runners-cpu` is queued
2. ARC listener signals the controller
3. Controller creates a runner pod → GKE autoscaler provisions a `c2-standard-8` node (~2-4 min cold start)
4. Runner pod registers with GitHub and picks up the job
5. After the job completes, the runner pod terminates; the node scales down after ~10 min idle

**Standard pool warm behavior:**
- `minRunners: 2` keeps two runner pods alive at all times
- Jobs targeting `runs-on: runners-standard` start in ~10 seconds (no cold start)

---

## Authentication: GitHub App

ARC authenticates to GitHub using a **GitHub App** (recommended over PAT for production):

- **App ID**: configured in `arc/config-arc.sh`
- **Installation ID**: configured in `arc/config-arc.sh`
- **Private Key**: PEM file at `GITHUB_APP_PRIVATE_KEY_PATH` (gitignored)

The GitHub App credentials are stored as a Kubernetes secret (`arc-github-secret`) in the `arc-runners` namespace, created by `03-deploy-runners.sh`. The secret is never committed to git.

**Required GitHub App permissions:**
- Repository → Actions: Read
- Repository → Administration: Read & Write
- Organization → Self-hosted runners: Read & Write (if using org-level runners)

---

## Deployment Steps

### 1. Provision the GKE cluster

```bash
cd gke-std-private-cluster
cp config.sh.example config.sh
# Edit config.sh with your project, VPC, and networking values
./create-gke-cluster.sh
```

### 2. Configure kubectl

```bash
gcloud container clusters get-credentials github-runners \
  --zone=us-central1-a \
  --project=YOUR_PROJECT_ID
```

### 3. Add runner node pools

```bash
./arc/01-add-node-pools.sh
```

### 4. Install ARC controller

```bash
./arc/02-install-arc.sh
```

### 5. Configure GitHub App credentials

```bash
cp arc/config-arc.sh.example arc/config-arc.sh   # if an example exists
# Edit arc/config-arc.sh:
#   - GITHUB_APP_ID
#   - GITHUB_APP_INSTALLATION_ID
#   - GITHUB_APP_PRIVATE_KEY_PATH  (path to your .pem file)
#   - GITHUB_CONFIG_URL            (org or repo URL)
```

### 6. Deploy runner scale sets

```bash
./arc/03-deploy-runners.sh
```

### 7. Validate

**Option A — Kubernetes level** (validates node pool routing without GitHub):
```bash
kubectl apply -f test-job.yaml
kubectl get jobs -n arc-runners
kubectl logs -n arc-runners -l test=arc-infra --prefix
kubectl delete -f test-job.yaml
```

**Option B — GitHub Actions level** (full end-to-end validation):

Trigger the workflow in `arc-runner-test/`:
- `test-all-runners.yml` — smoke test all three pools simultaneously (recommended first run)
- `test-standard-runners.yml` — detailed standard pool validation
- `test-cpu-runners.yml` — detailed CPU pool validation
- `test-memory-runners.yml` — detailed memory pool validation

---

## Using Runners in Your Workflows

Reference a runner pool by its scale set name in `runs-on`:

```yaml
jobs:
  build:
    runs-on: runners-standard   # General CI — 4 vCPU / 16 GB, always warm

  compile:
    runs-on: runners-cpu        # CPU-intensive — 8 vCPU / 32 GB, scale-from-zero

  data-processing:
    runs-on: runners-memory     # Memory-intensive — 8 vCPU / 64 GB, scale-from-zero
```

The runner scale sets must be configured against the same GitHub org/repo as the workflow. The `GITHUB_CONFIG_URL` in `arc/config-arc.sh` controls this.

---

## Troubleshooting

**Runner pods not starting:**
```bash
kubectl get autoscalingrunnersets -n arc-runners
kubectl get pods -n arc-runners
kubectl describe pod <runner-pod> -n arc-runners
```

**Controller issues:**
```bash
kubectl get pods -n arc-systems
kubectl logs -n arc-systems -l app.kubernetes.io/name=gha-runner-scale-set-controller
```

**Node not provisioning (cpu/memory pools):**
```bash
kubectl get events -n arc-runners --sort-by='.lastTimestamp'
# Look for cluster autoscaler events
kubectl describe nodes | grep -A5 "Taints\|Labels"
```

**Job stuck in queue (GitHub side):**
- Verify the GitHub App is installed on the correct org/repo
- Check `GITHUB_CONFIG_URL` matches the repo running the workflow
- Confirm the ARC listener pod in `arc-runners` is Running
