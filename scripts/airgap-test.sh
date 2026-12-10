#!/usr/bin/env bash
# Deploy the packages on a kind cluster with no internet access.
#
# Usage: scripts/airgap-test.sh <init-package> <app-package> [zarf verify flags for the app package]
#
# The cluster and the zarf client run on a Docker bridge network with IP masquerading
# turned off, so outbound traffic never gets a reply. (kind can't start on an
# --internal network because its node setup needs a default gateway.)
set -euo pipefail

INIT_PKG="$(realpath "$1")"
APP_PKG="$(realpath "$2")"
shift 2
APP_VERIFY=("$@")

NET="${NET:-zarf-airgap}"
CLUSTER="${CLUSTER:-zarf-airgap}"
ZARF="${ZARF:-$(command -v zarf)}"
BASE_IMAGE="gcr.io/distroless/static-debian12:nonroot@sha256:afa5c872c891853ca7fcf1f12c3edb23f7eeef36189728842dd51042ff57f7ab"
ISSUER="https://token.actions.githubusercontent.com"
# Identity that actually signs the official v1.1.0 init package (see zarf-dev/zarf#5743).
INIT_IDENTITY="${INIT_IDENTITY:-https://github.com/zarf-dev/zarf/.github/workflows/publish-v1beta1-init-package.yml@refs/tags/v1.1.0}"

WORK="$(mktemp -d "${TMPDIR:-/tmp}/zarf-airgap.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

# Run zarf inside a container on the isolated network.
zarf_offline() {
  docker run --rm --network "$NET" --user "$(id -u):$(id -g)" \
    -e HOME=/work/home -e KUBECONFIG=/work/kubeconfig \
    -v "$WORK:/work" -v "$ZARF:/zarf:ro" -w /work \
    "$BASE_IMAGE" /zarf "$@"
}
kubectl_offline() { zarf_offline tools kubectl -n osv-scan "$@"; }

echo "==> Creating network and cluster"
docker network inspect "$NET" >/dev/null 2>&1 ||
  docker network create -o com.docker.network.bridge.enable_ip_masquerade=false \
    --subnet 172.30.0.0/24 "$NET" >/dev/null
kind get clusters | grep -qx "$CLUSTER" ||
  KIND_EXPERIMENTAL_DOCKER_NETWORK="$NET" kind create cluster --name "$CLUSTER" --wait 180s
kind get kubeconfig --internal --name "$CLUSTER" > "$WORK/kubeconfig"
cp "$INIT_PKG" "$APP_PKG" "$WORK/"
INIT_PKG="$(basename "$INIT_PKG")"
APP_PKG="$(basename "$APP_PKG")"

echo "==> Checking there is no internet access"
if docker exec "$CLUSTER-control-plane" curl -s -m 10 -o /dev/null https://ghcr.io/v2/; then
  echo "error: cluster node can reach ghcr.io" >&2
  exit 1
fi
probe="zarf-egress-probe-$$"
docker run -d --name "$probe" --network "$NET" -e HOME=/tmp -v "$ZARF:/zarf:ro" \
  "$BASE_IMAGE" /zarf tools registry digest ghcr.io/google/osv-scanner:v2.7.1 >/dev/null
status="$(timeout 30 docker wait "$probe" 2>/dev/null || echo timeout)"
docker rm -f "$probe" >/dev/null
if [ "$status" = "0" ]; then
  echo "error: zarf client can reach ghcr.io" >&2
  exit 1
fi
echo "    ghcr.io is unreachable from the cluster and the client"

echo "==> Initializing the cluster (signature required)"
zarf_offline init "$INIT_PKG" --confirm --verify --no-color \
  --certificate-identity "$INIT_IDENTITY" --certificate-oidc-issuer "$ISSUER"

echo "==> Deploying the app package"
if [ ${#APP_VERIFY[@]} -gt 0 ]; then
  zarf_offline package deploy "$APP_PKG" --confirm --verify --no-color "${APP_VERIFY[@]}"
else
  echo "    no verify flags given, deploying an unsigned local build"
  zarf_offline package deploy "$APP_PKG" --confirm --no-color
fi

echo "==> Scan results"
kubectl_offline wait --for=condition=failed job/osv-offline-scan --timeout=300s >/dev/null || true
kubectl_offline logs job/osv-offline-scan | grep -E "^(Scanned|Total)"
echo "    image: $(kubectl_offline get pods -o jsonpath='{.items[0].spec.containers[0].image}')"
