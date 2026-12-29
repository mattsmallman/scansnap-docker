FROM debian:trixie-slim

RUN apt-get update && apt-get install -y --no-install-recommends \
    sane-utils \
    libsane1 \
    imagemagick \
    ghostscript \
    qpdf \
    curl \
    socat \
    jq \
    ca-certificates \
    && rm -rf /var/lib/apt/lists/*

# Allow ImageMagick to process PDFs (disabled by default)
RUN sed -i 's/rights="none" pattern="PDF"/rights="read|write" pattern="PDF"/' /etc/ImageMagick-*/policy.xml || true

COPY mode-lib.sh doc-lib.sh immich-lib.sh inbox-lib.sh photocrop.sh /usr/local/lib/scansnap/
COPY scan-loop.sh mode-api.sh /usr/local/bin/
RUN chmod +x /usr/local/bin/scan-loop.sh /usr/local/bin/mode-api.sh

CMD ["/usr/local/bin/scan-loop.sh"]
