#!/bin/bash

################################################################################
# Step 2: Install ARC (Actions Runner Controller)
#
# Installs the ARC controller into the arc-systems namespace using Helm.
# The controller manages runner scale sets and communicates with GitHub's
# Actions Service to receive workflow job queuing signals.
#
# Auth: GitHub App credentials are stored in a Kubernetes secret. The controller
# itself does not need GitHub auth — only the runner scale sets do (step 3).
#
# Prerequisites:
#   - GKE cluster is running with runner node pools added (step 1)
#   - kubectl is configured for the cluster
#   - helm is installed
#   - arc/config-arc.sh is populated with GitHub App credentials
#
# Usage:
#   ./arc/02-install-arc.sh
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
ARC_CONTROLLER_CHART="gha-runner-scale-set-controller"

################################################################################
# Check prerequisites
################################################################################

check_prerequisites() {
    log_info "Checking prerequisites..."

    if ! command -v helm &>/dev/null; then
        log_error "helm is not installed. Install from https://helm.sh/docs/intro/install/"
        exit 1
    fi

    if ! command -v kubectl &>/dev/null; then
        log_error "kubectl is not installed."
        exit 1
    fi

    if ! kubectl cluster-info &>/dev/null; then
        log_error "Cannot reach the cluster. Run: gcloud container clusters get-credentials $CLUSTER_NAME --zone=$ZONE"
        exit 1
    fi

    log_success "Prerequisites OK"
}

################################################################################
# Create namespace
################################################################################

create_namespace() {
    log_info "Creating namespace: $ARC_SYSTEMS_NAMESPACE..."

    if kubectl get namespace "$ARC_SYSTEMS_NAMESPACE" &>/dev/null; then
        log_warning "Namespace $ARC_SYSTEMS_NAMESPACE already exists — skipping."
    else
        kubectl create namespace "$ARC_SYSTEMS_NAMESPACE"
        log_success "Namespace $ARC_SYSTEMS_NAMESPACE created."
    fi
}

################################################################################
# Install ARC controller
################################################################################

install_controller() {
    log_info "Installing ARC controller (chart version: $ARC_CHART_VERSION)..."

    helm upgrade --install arc \
        "$ARC_HELM_REPO/$ARC_CONTROLLER_CHART" \
        --version "$ARC_CHART_VERSION" \
        --namespace "$ARC_SYSTEMS_NAMESPACE" \
        --values "$SCRIPT_DIR/values/controller-values.yaml" \
        --wait \
        --timeout 5m

    log_success "ARC controller installed."
}

################################################################################
# Verify
################################################################################

verify_controller() {
    log_info "Verifying ARC controller..."

    echo ""
    kubectl get pods -n "$ARC_SYSTEMS_NAMESPACE"
    echo ""

    CONTROLLER_POD=$(kubectl get pods -n "$ARC_SYSTEMS_NAMESPACE" \
        -l app.kubernetes.io/name=gha-runner-scale-set-controller \
        -o jsonpath='{.items[0].metadata.name}' 2>/dev/null || echo "")

    if [ -n "$CONTROLLER_POD" ]; then
        log_success "ARC controller pod: $CONTROLLER_POD"
        kubectl get pod "$CONTROLLER_POD" -n "$ARC_SYSTEMS_NAMESPACE" \
            -o jsonpath='{.status.phase}' | xargs -I{} echo "  Status: {}"
    else
        log_warning "Could not find controller pod — check: kubectl get pods -n $ARC_SYSTEMS_NAMESPACE"
    fi
}

################################################################################
# Main
################################################################################

main() {
    echo ""
    log_info "Installing ARC Controller"
    log_info "Namespace:     $ARC_SYSTEMS_NAMESPACE"
    log_info "Chart version: $ARC_CHART_VERSION"
    echo ""

    check_prerequisites
    create_namespace
    install_controller
    verify_controller

    echo ""
    log_success "ARC controller is running."
    log_info "Next step: run arc/03-deploy-runners.sh to deploy runner scale sets."
    echo ""
}

main "$@"
