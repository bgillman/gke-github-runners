#!/bin/bash

################################################################################
# Step 3: Deploy GitHub Runner Scale Sets
#
# Deploys three ARC runner scale sets into the arc-runners namespace:
#
#   runners-standard  →  np-runners-standard  (e2-standard-4,  minRunners=2)
#   runners-cpu       →  np-runners-cpu        (c2-standard-8,  minRunners=0)
#   runners-memory    →  np-runners-memory     (n2-highmem-8,   minRunners=0)
#
# Each scale set is configured to:
#   - Authenticate to GitHub via the GitHub App credentials in config-arc.sh
#   - Schedule runner pods only on their dedicated node pool (nodeSelector + toleration)
#   - Scale to zero when idle (cpu/memory pools) or keep 2 warm (standard pool)
#
# GitHub App secret is created in the arc-runners namespace before deploying.
# If the secret already exists it is replaced (safe to re-run).
#
# Prerequisites:
#   - ARC controller is running (step 2)
#   - arc/config-arc.sh is populated with GitHub App credentials
#   - Private key PEM file exists at GITHUB_APP_PRIVATE_KEY_PATH
#
# Usage:
#   ./arc/03-deploy-runners.sh
#
# To redeploy a single scale set:
#   DEPLOY_ONLY=runners-cpu ./arc/03-deploy-runners.sh
################################################################################

set -e
set -u

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(dirname "$SCRIPT_DIR")"

# Load configs
if [ -f "$ROOT_DIR/config.sh" ]; then
    source "$ROOT_DIR/config.sh"
else
    echo "ERROR: config.sh not found in $ROOT_DIR"
    exit 1
fi

if [ -f "$SCRIPT_DIR/config-arc.sh" ]; then
    source "$SCRIPT_DIR/config-arc.sh"
else
    echo "ERROR: arc/config-arc.sh not found."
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

ARC_HELM_REPO="oci://ghcr.io/actions/actions-runner-controller-charts"
ARC_RUNNER_CHART="gha-runner-scale-set"

# Optional: set DEPLOY_ONLY=runners-cpu to redeploy a single scale set
DEPLOY_ONLY="${DEPLOY_ONLY:-}"

################################################################################
# Check prerequisites
################################################################################

check_prerequisites() {
    log_info "Checking prerequisites..."

    if ! command -v helm &>/dev/null; then
        log_error "helm is not installed."
        exit 1
    fi

    if ! kubectl cluster-info &>/dev/null; then
        log_error "Cannot reach the cluster."
        exit 1
    fi

    # Verify controller is running
    CONTROLLER_RUNNING=$(kubectl get pods -n "$ARC_SYSTEMS_NAMESPACE" \
        -l app.kubernetes.io/name=gha-runner-scale-set-controller \
        --field-selector=status.phase=Running \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || echo "")

    if [ -z "$CONTROLLER_RUNNING" ]; then
        log_error "ARC controller is not running in $ARC_SYSTEMS_NAMESPACE."
        log_error "Run arc/02-install-arc.sh first."
        exit 1
    fi

    # Verify private key file exists
    if [ -z "${GITHUB_PAT:-}" ]; then
        if [ ! -f "$GITHUB_APP_PRIVATE_KEY_PATH" ]; then
            log_error "GitHub App private key not found: $GITHUB_APP_PRIVATE_KEY_PATH"
            log_error "Set GITHUB_APP_PRIVATE_KEY_PATH in arc/config-arc.sh."
            exit 1
        fi
    fi

    log_success "Prerequisites OK"
}

################################################################################
# Create namespace
################################################################################

create_namespace() {
    log_info "Creating namespace: $ARC_RUNNERS_NAMESPACE..."

    if kubectl get namespace "$ARC_RUNNERS_NAMESPACE" &>/dev/null; then
        log_warning "Namespace $ARC_RUNNERS_NAMESPACE already exists — skipping."
    else
        kubectl create namespace "$ARC_RUNNERS_NAMESPACE"
        log_success "Namespace $ARC_RUNNERS_NAMESPACE created."
    fi
}

################################################################################
# Create GitHub App secret
# This secret is referenced by all three runner scale sets.
################################################################################

create_github_secret() {
    log_info "Creating GitHub App secret in namespace: $ARC_RUNNERS_NAMESPACE..."

    # Delete existing secret if present (allows re-runs)
    kubectl delete secret arc-github-secret \
        -n "$ARC_RUNNERS_NAMESPACE" \
        --ignore-not-found

    if [ -n "${GITHUB_PAT:-}" ]; then
        # Option B: Personal Access Token
        kubectl create secret generic arc-github-secret \
            -n "$ARC_RUNNERS_NAMESPACE" \
            --from-literal=github_token="$GITHUB_PAT"
        log_success "GitHub PAT secret created."
    else
        # Option A: GitHub App (recommended)
        kubectl create secret generic arc-github-secret \
            -n "$ARC_RUNNERS_NAMESPACE" \
            --from-literal=github_app_id="$GITHUB_APP_ID" \
            --from-literal=github_app_installation_id="$GITHUB_APP_INSTALLATION_ID" \
            --from-file=github_app_private_key="$GITHUB_APP_PRIVATE_KEY_PATH"
        log_success "GitHub App secret created (App ID: $GITHUB_APP_ID)."
    fi
}

################################################################################
# Deploy a runner scale set
################################################################################

deploy_scale_set() {
    local release_name="$1"
    local values_file="$2"

    log_info "Deploying scale set: $release_name..."

    helm upgrade --install "$release_name" \
        "$ARC_HELM_REPO/$ARC_RUNNER_CHART" \
        --version "$ARC_CHART_VERSION" \
        --namespace "$ARC_RUNNERS_NAMESPACE" \
        --values "$values_file" \
        --set githubConfigUrl="$GITHUB_CONFIG_URL" \
        --set githubConfigSecret="arc-github-secret" \
        --wait \
        --timeout 5m

    log_success "Scale set $release_name deployed."
}

################################################################################
# Verify
################################################################################

verify_runners() {
    log_info "Verifying runner scale sets..."
    echo ""

    echo "--- Helm releases ---"
    helm list -n "$ARC_RUNNERS_NAMESPACE"
    echo ""

    echo "--- AutoscalingRunnerSet resources ---"
    kubectl get autoscalingrunnersets -n "$ARC_RUNNERS_NAMESPACE" 2>/dev/null || \
        log_warning "AutoscalingRunnerSet CRD not yet visible — controller may still be starting."
    echo ""

    echo "--- Listener pods ---"
    kubectl get pods -n "$ARC_RUNNERS_NAMESPACE" 2>/dev/null
    echo ""
}

################################################################################
# Main
################################################################################

main() {
    echo ""
    log_info "Deploying ARC Runner Scale Sets"
    log_info "Namespace:      $ARC_RUNNERS_NAMESPACE"
    log_info "Config URL:     $GITHUB_CONFIG_URL"
    log_info "Chart version:  $ARC_CHART_VERSION"
    echo ""

    check_prerequisites
    create_namespace
    create_github_secret
    echo ""

    if [ -z "$DEPLOY_ONLY" ] || [ "$DEPLOY_ONLY" = "runners-standard" ]; then
        deploy_scale_set "runners-standard" "$SCRIPT_DIR/values/runners-standard-values.yaml"
    fi

    if [ -z "$DEPLOY_ONLY" ] || [ "$DEPLOY_ONLY" = "runners-cpu" ]; then
        deploy_scale_set "runners-cpu" "$SCRIPT_DIR/values/runners-cpu-values.yaml"
    fi

    if [ -z "$DEPLOY_ONLY" ] || [ "$DEPLOY_ONLY" = "runners-memory" ]; then
        deploy_scale_set "runners-memory" "$SCRIPT_DIR/values/runners-memory-values.yaml"
    fi

    echo ""
    verify_runners

    echo ""
    log_success "Runner scale sets deployed."
    log_info "Validate with: arc-runner-test/.github/workflows/test-all-runners.yml"
    echo ""
}

main "$@"
