#!/bin/bash

################################################################################
# Step 1: Add GitHub Runner Node Pools to GKE Cluster
#
# Creates three dedicated node pools optimized for different workload types:
#
#   np-runners-standard  e2-standard-4   (4 vCPU / 16 GB)  — general CI jobs
#   np-runners-cpu       c2-standard-8   (8 vCPU / 32 GB)  — compute-heavy jobs
#   np-runners-memory    n2-highmem-8    (8 vCPU / 64 GB)  — memory-heavy jobs
#
# Each node pool is:
#   - Tainted with dedicated=github-runner:NoSchedule  (only ARC runners schedule here)
#   - Labeled with runner-type=<type>                  (for nodeSelector routing)
#   - Cluster autoscaler enabled (scale-to-zero for cpu/memory pools)
#
# Prerequisites:
#   - GKE cluster already exists (run create-gke-cluster.sh first)
#   - config.sh is populated
#
# Usage:
#   source config.sh && ./arc/01-add-node-pools.sh
################################################################################

set -e
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

# Load cluster config
if [ -f "$ROOT_DIR/config.sh" ]; then
    source "$ROOT_DIR/config.sh"
else
    echo "ERROR: config.sh not found in $ROOT_DIR"
    echo "Copy config.sh.example to config.sh and fill in your values."
    exit 1
fi

# Load ARC config (for node pool names)
if [ -f "$SCRIPT_DIR/config-arc.sh" ]; then
    source "$SCRIPT_DIR/config-arc.sh"
else
    echo "ERROR: arc/config-arc.sh not found."
    echo "Copy arc/config-arc.sh.example to arc/config-arc.sh and fill in your values."
    exit 1
fi

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
BLUE='\033[0;34m'
NC='\033[0m'

log_info()    { echo -e "${BLUE}[INFO]${NC} $1"; }
log_success() { echo -e "${GREEN}[SUCCESS]${NC} $1"; }
log_warning() { echo -e "${YELLOW}[WARNING]${NC} $1"; }
log_error()   { echo -e "${RED}[ERROR]${NC} $1"; }

################################################################################
# Add Standard Runner Node Pool
# Machine: e2-standard-4 (4 vCPU / 16 GB)
# Purpose: General-purpose CI — always warm, minRunners=2
################################################################################

add_standard_pool() {
    log_info "Adding node pool: $NP_STANDARD (e2-standard-4, 4 vCPU / 16 GB)..."

    gcloud container node-pools create "$NP_STANDARD" \
        --cluster="$CLUSTER_NAME" \
        --project="$PROJECT_ID" \
        --zone="$ZONE" \
        \
        `# Machine` \
        --machine-type="e2-standard-4" \
        --disk-type="pd-balanced" \
        --disk-size="100" \
        --image-type="COS_CONTAINERD" \
        \
        `# Autoscaling — keep 1 warm node at minimum` \
        --enable-autoscaling \
        --min-nodes="1" \
        --max-nodes="10" \
        --num-nodes="2" \
        \
        `# Routing — taint keeps non-runner pods off this pool` \
        --node-taints="dedicated=github-runner:NoSchedule" \
        --node-labels="runner-type=standard" \
        \
        `# Maintenance` \
        --enable-autorepair \
        --enable-autoupgrade \
        --max-surge-upgrade="1" \
        --max-unavailable-upgrade="0" \
        \
        `# Security` \
        --metadata=disable-legacy-endpoints=true \
        --workload-metadata=GKE_METADATA

    log_success "Node pool $NP_STANDARD created."
}

################################################################################
# Add CPU-Optimized Runner Node Pool
# Machine: c2-standard-8 (8 vCPU / 32 GB)
# Purpose: Compute-heavy jobs — scales from zero
################################################################################

add_cpu_pool() {
    log_info "Adding node pool: $NP_CPU (c2-standard-8, 8 vCPU / 32 GB)..."

    gcloud container node-pools create "$NP_CPU" \
        --cluster="$CLUSTER_NAME" \
        --project="$PROJECT_ID" \
        --zone="$ZONE" \
        \
        `# Machine` \
        --machine-type="c2-standard-8" \
        --disk-type="pd-balanced" \
        --disk-size="100" \
        --image-type="COS_CONTAINERD" \
        \
        `# Autoscaling — scale from zero` \
        --enable-autoscaling \
        --min-nodes="0" \
        --max-nodes="5" \
        --num-nodes="0" \
        \
        `# Routing` \
        --node-taints="dedicated=github-runner:NoSchedule" \
        --node-labels="runner-type=cpu" \
        \
        `# Maintenance` \
        --enable-autorepair \
        --enable-autoupgrade \
        --max-surge-upgrade="1" \
        --max-unavailable-upgrade="0" \
        \
        `# Security` \
        --metadata=disable-legacy-endpoints=true \
        --workload-metadata=GKE_METADATA

    log_success "Node pool $NP_CPU created."
}

################################################################################
# Add Memory-Optimized Runner Node Pool
# Machine: n2-highmem-8 (8 vCPU / 64 GB)
# Purpose: Memory-heavy jobs — scales from zero
################################################################################

add_memory_pool() {
    log_info "Adding node pool: $NP_MEMORY (n2-highmem-8, 8 vCPU / 64 GB)..."

    gcloud container node-pools create "$NP_MEMORY" \
        --cluster="$CLUSTER_NAME" \
        --project="$PROJECT_ID" \
        --zone="$ZONE" \
        \
        `# Machine` \
        --machine-type="n2-highmem-8" \
        --disk-type="pd-balanced" \
        --disk-size="100" \
        --image-type="COS_CONTAINERD" \
        \
        `# Autoscaling — scale from zero` \
        --enable-autoscaling \
        --min-nodes="0" \
        --max-nodes="5" \
        --num-nodes="0" \
        \
        `# Routing` \
        --node-taints="dedicated=github-runner:NoSchedule" \
        --node-labels="runner-type=memory" \
        \
        `# Maintenance` \
        --enable-autorepair \
        --enable-autoupgrade \
        --max-surge-upgrade="1" \
        --max-unavailable-upgrade="0" \
        \
        `# Security` \
        --metadata=disable-legacy-endpoints=true \
        --workload-metadata=GKE_METADATA

    log_success "Node pool $NP_MEMORY created."
}

################################################################################
# Verify
################################################################################

verify_pools() {
    log_info "Verifying node pools..."
    gcloud container node-pools list \
        --cluster="$CLUSTER_NAME" \
        --project="$PROJECT_ID" \
        --zone="$ZONE" \
        --format="table(name,config.machineType,autoscaling.minNodeCount,autoscaling.maxNodeCount,status)"
}

################################################################################
# Main
################################################################################

main() {
    echo ""
    log_info "Adding GitHub Runner Node Pools to cluster: $CLUSTER_NAME"
    echo ""

    add_standard_pool
    echo ""
    add_cpu_pool
    echo ""
    add_memory_pool
    echo ""
    verify_pools

    echo ""
    log_success "All runner node pools created successfully."
    log_info "Next step: run arc/02-install-arc.sh to install the ARC controller."
    echo ""
}

main "$@"
