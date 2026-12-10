#!/usr/bin/env bash
# Download and verify the OSV-Scanner release and the offline vulnerability databases.
# Results go to build/evidence.json. Needs network, slsa-verifier and jq.
#
# Usage: scripts/fetch-upstream.sh [version]
set -euo pipefail

VERSION="${1:-v2.7.1}"
ECOSYSTEMS="${ECOSYSTEMS:-PyPI Go}"
UPSTREAM="google/osv-scanner"
OUT="build"
REL="https://github.com/${UPSTREAM}/releases/download/${VERSION}"

rm -rf "$OUT" && mkdir -p "$OUT/db/osv-scalibr"
cd "$OUT"

echo "==> Fetching ${UPSTREAM} ${VERSION}"
curl -sSfL -o osv-scanner "${REL}/osv-scanner_linux_amd64"
curl -sSfL -o osv-scanner.intoto.jsonl "${REL}/multiple.intoto.jsonl"
curl -sSfL -o SHA256SUMS "${REL}/osv-scanner_SHA256SUMS"

echo "==> Checking the published checksum"
grep ' osv-scanner_linux_amd64$' SHA256SUMS | sed 's/osv-scanner_linux_amd64/osv-scanner/' | sha256sum -c -

echo "==> Verifying SLSA provenance"
slsa-verifier verify-artifact osv-scanner \
  --provenance-path osv-scanner.intoto.jsonl \
  --source-uri "github.com/${UPSTREAM}" \
  --source-tag "${VERSION}"
chmod +x osv-scanner

echo "==> Downloading offline vulnerability databases"
dbs="[]"
for eco in $ECOSYSTEMS; do
  url="https://osv-vulnerabilities.storage.googleapis.com/${eco}/all.zip"
  mkdir -p "db/osv-scalibr/${eco}"
  curl -sSfL -o "db/osv-scalibr/${eco}/all.zip" "$url"
  sum=$(sha256sum "db/osv-scalibr/${eco}/all.zip" | cut -d' ' -f1)
  size=$(stat -c %s "db/osv-scalibr/${eco}/all.zip")
  dbs=$(jq -c --arg e "$eco" --arg u "$url" --arg s "$sum" --argjson n "$size" \
    '. + [{ecosystem:$e, url:$u, sha256:$s, bytes:$n, signed:false}]' <<<"$dbs")
done

jq -n \
  --arg upstream "$UPSTREAM" --arg version "$VERSION" \
  --arg bin "$(sha256sum osv-scanner | cut -d' ' -f1)" \
  --arg prov "$(sha256sum osv-scanner.intoto.jsonl | cut -d' ' -f1)" \
  --arg verifier "$(slsa-verifier version 2>&1 | awk '/GitVersion/{print $2}')" \
  --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --argjson dbs "$dbs" \
  '{
    upstream: $upstream, version: $version, verified_at: $at,
    binary: {name: "osv-scanner_linux_amd64", sha256: $bin,
             checksum: "matched SHA256SUMS from the release",
             provenance: {file: "osv-scanner.intoto.jsonl", sha256: $prov,
                          verifier: ("slsa-verifier " + $verifier),
                          source_uri: ("github.com/" + $upstream), source_tag: $version,
                          result: "PASSED"}},
    upstream_image: {ref: ("ghcr.io/google/osv-scanner:" + $version),
                     signed: false, attested: false,
                     note: "no cosign signature, OCI referrer or GitHub attestation found, so this package does not use it"},
    vulnerability_databases: $dbs,
    gaps: [
      "upstream container image is unsigned and unattested",
      "offline vulnerability DB zips are served without signatures; only their hashes at fetch time are recorded",
      "SLSA provenance cannot be re-verified inside the air gap with slsa-verifier (TUF refresh needs network)"
    ]
  }' > evidence.json

echo "==> Done"
jq . evidence.json
