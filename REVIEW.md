# Review guidelines — scansnap-docker

A container that watches a Fujitsu ScanSnap's scan button over USB and writes each scan as a PDF into a Paperless-ngx consume directory (`scan-loop.sh`).
There is no CI and no published image: the host builds from the repo (`build: .` in `docker-compose.yml`). The repo is public.

## Blocking

- **Nothing personal is committed**: no real paths, hostnames, IP addresses, heartbeat URLs or credentials. `HC_URL` is set outside the repo and defaults to empty. `.env.example` keeps placeholder values such as `/path/to/paperless/consume`.
- **The loop never exits because the scanner is gone.** The scanner drops off USB in standby. The outer `while true` and `LOST_AFTER` send it back to waiting. The script uses `set -uo pipefail` without `-e`, and commands that may fail end in `|| true`. Don't add `set -e`.
- **`/tmp/scanner-ok` stays fresh.** The Docker healthcheck fails when it is older than 60 seconds. Every path through the loop touches it, standby included. A new wait or blocking step must keep it fresh.
- **Heartbeats never break scanning.** `hc()` does nothing when `HC_URL` is empty and only logs a failed ping. Pings go hourly (`HC_EVERY`) and to `/fail` on a scan timeout or a failed PDF.
- **`scanimage` runs under `timeout 120`** so a feeder hang cannot stall the loop.
- **Inbox files are taken only once settled.** `inbox-lib.sh` waits for size and modification time to stop changing, and deletes the original only after the copy is in `PHOTO_DIR`.
- **Only finished PDFs go to `/output`.** Pages are processed in a `mktemp -d` directory, which is removed afterwards.
- **USB access** is the `/dev/bus/usb` bind mount and `device_cgroup_rules: 'c 189:* rmw'`. Don't replace it with `privileged: true`.
- The `Dockerfile`'s `sed` on `/etc/ImageMagick-6/policy.xml` enables PDF output. Keep it unless the PDF step changes.

## Conventions

- A new setting gets a default in `scan-loop.sh` and in `docker-compose.yml`'s `environment`, and a placeholder in `.env.example` unless it is private.
- Log lines for a scan start with `[$TIMESTAMP]`.
