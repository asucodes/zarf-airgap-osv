# OSV-Scanner with offline vulnerability databases. Build after scripts/fetch-upstream.sh.
FROM gcr.io/distroless/static-debian12:nonroot@sha256:afa5c872c891853ca7fcf1f12c3edb23f7eeef36189728842dd51042ff57f7ab

LABEL org.opencontainers.image.source="https://github.com/asucodes/zarf-airgap-osv" \
      org.opencontainers.image.description="OSV-Scanner (verified upstream binary) with an offline vulnerability DB snapshot"

COPY build/osv-scanner /usr/local/bin/osv-scanner
COPY build/db /osv-db
COPY build/evidence.json build/osv-scanner.intoto.jsonl /evidence/

ENV OSV_SCANNER_LOCAL_DB_CACHE_DIRECTORY=/osv-db
ENTRYPOINT ["/usr/local/bin/osv-scanner"]
