# zarf-airgap-osv

Deliver [OSV-Scanner](https://github.com/google/osv-scanner) to an air-gapped Kubernetes cluster with [Zarf](https://github.com/zarf-dev/zarf), and keep it verifiable from the upstream release to the running pod.

## Requirements

Zarf v1.1.0. The air-gap test also needs Docker and kind; local builds need `slsa-verifier` and `jq`.

## How it works

1. **Verify upstream.** `scripts/fetch-upstream.sh` downloads the OSV-Scanner release binary and checks it against the release checksums and its SLSA provenance. It also downloads the offline vulnerability databases and records their hashes.
2. **Build an image.** `image/Dockerfile` puts the verified binary and the databases into a distroless image. The upstream image isn't used because it isn't signed.
3. **Package and sign.** On a tag push, `.github/workflows/release.yml` builds the image and the Zarf package, signs both with Sigstore (keyless), and publishes them to GHCR and the GitHub release.
4. **Deploy offline.** Zarf verifies the package with no network, pushes the image to the in-cluster registry and runs a scan Job.

## Verify a release

```bash
zarf package verify zarf-package-osv-scanner-offline-amd64-0.1.0.tar.zst \
  --certificate-identity "https://github.com/asucodes/zarf-airgap-osv/.github/workflows/release.yml@refs/tags/v0.1.0" \
  --certificate-oidc-issuer "https://token.actions.githubusercontent.com"
```

This works offline. Use the exact identity rather than a regex: the release workflow only runs on tag pushes, so the identity always ends in the tag that was built.

To check the image (needs network):

```bash
gh attestation verify oci://ghcr.io/asucodes/zarf-airgap-osv/osv-scanner-offline:v0.1.0 --owner asucodes
```

## Deploy

On a cluster that already has Zarf initialized:

```bash
zarf package deploy zarf-package-osv-scanner-offline-amd64-0.1.0.tar.zst --confirm --verify \
  --certificate-identity "https://github.com/asucodes/zarf-airgap-osv/.github/workflows/release.yml@refs/tags/v0.1.0" \
  --certificate-oidc-issuer "https://token.actions.githubusercontent.com"

zarf tools kubectl -n osv-scan logs job/osv-offline-scan
```

The sample lockfiles pin old versions on purpose, so the scan finds vulnerabilities and the Job ends as `Failed` (OSV-Scanner exits 1 when it finds any). Replace `manifests/scan-input.yaml` with your own lockfiles.

## Test it air-gapped on kind

```bash
zarf tools download-init
./scripts/airgap-test.sh zarf-init-amd64-v1.1.0.tar.zst zarf-package-osv-scanner-offline-amd64-0.1.0.tar.zst \
  --certificate-identity "https://github.com/asucodes/zarf-airgap-osv/.github/workflows/release.yml@refs/tags/v0.1.0" \
  --certificate-oidc-issuer "https://token.actions.githubusercontent.com"
```

The script creates a kind cluster on a Docker network with no internet access, checks that nothing can reach `ghcr.io`, then runs `zarf init` and `zarf package deploy` (both with `--verify`) and prints the scan summary. Requires Docker, kind and zarf.

## Build locally

```bash
./scripts/fetch-upstream.sh v2.7.1     # needs slsa-verifier and jq
docker build -f image/Dockerfile -t ghcr.io/asucodes/zarf-airgap-osv/osv-scanner-offline:dev .
zarf tools yq '.components[0].images[0].source = "daemon"' zarf.yaml > /tmp/zarf.yaml && cp /tmp/zarf.yaml zarf.yaml
zarf package create . --confirm
git checkout zarf.yaml
```

Local builds are unsigned. Run `airgap-test.sh` without the `--certificate-*` flags to deploy one.

## What's verified

| Artifact | Check |
|---|---|
| OSV-Scanner binary | Release checksum and SLSA provenance, pinned to `google/osv-scanner` at the release tag |
| Offline vulnerability databases | Hash recorded at download time (upstream doesn't sign them) |
| Image | Keyless cosign signature and GitHub build provenance |
| Zarf package | Keyless signature from the tag-triggered release workflow |

The results are written to `build/evidence.json`. That file is copied into the image (`/evidence/`), attached to the package, and uploaded with each release as `upstream-evidence.json`.

## Notes

- The upstream checks run before the air gap because `slsa-verifier` needs network access to refresh Sigstore's trust root. Zarf doesn't: it ships the trust root in its binary.
- The official Zarf v1.1.0 init package is signed by `publish-v1beta1-init-package.yml`, not the `release.yml` identity in Zarf's docs. See [zarf-dev/zarf#5743](https://github.com/zarf-dev/zarf/issues/5743).
- kind doesn't start on a Docker `--internal` network, so the test uses a bridge network with IP masquerading turned off instead.
