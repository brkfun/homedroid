#!/usr/bin/env bash
# The aarch64 branch of the catalog entry: run its install script and run command, as Homedroid
# does (/bin/sh -euc, same env), in Alpine on an arm64 runner. No proot and no phone, only the
# download, checksum, binary and first start on arm64.
set -uo pipefail
OUT="$PWD/out"
mkdir -p "$OUT" dl
L="$OUT/arm64.log"
log() { echo "[$(date -u +%T)] $*" | tee -a "$L"; }
CAT=hd/app/src/main/assets/apps.json
IMG=alpine:3.24
B=http://127.0.0.1:15212
PW=""

secret() {
  [ -n "$1" ] || return 0
  echo "::add-mask::$1"
  printf '%s
' "$1" >>dl/secrets.txt
}

redact_all() {
  python3 redact.py "$OUT" dl/secrets.txt
}
trap redact_all EXIT

jq -r '.[] | select(.id == "filex") | .install' "$CAT" >dl/install.sh
jq -r '.[] | select(.id == "filex") | .run[2]' "$CAT" >dl/run.sh
jq -r '.[] | select(.id == "filex") | .env | to_entries[] | "\(.key)=\(.value)"' "$CAT" >dl/env.list
VER=$(jq -r '.[] | select(.id == "filex") | .update.target' "$CAT")
SUMA=$(sed -n 's/.*aarch64).*SUM=\([0-9a-f]\{64\}\).*/\1/p' dl/install.sh)
log "runner: $(uname -m), image $IMG, catalog filex $VER, aarch64 tarball sha256 $SUMA"
docker pull -q $IMG >/dev/null 2>&1 || IMG=alpine:latest
log "alpine in the image: $(docker run --rm $IMG cat /etc/alpine-release) ($IMG)"

docker run -d --name fx --env-file dl/env.list -p 15212:5212 -v "$PWD/dl:/hd:ro" -v fxdata:/var/lib/filex -v fxfiles:/srv/filex \
  $IMG sh -c 'sleep infinity' >/dev/null
docker exec fx /bin/sh -euc "$(cat dl/install.sh)" >"$OUT/install-output.txt" 2>&1
log "install script exit $? ($(wc -l <"$OUT/install-output.txt") lines of output)"
log "apk --print-arch in the container: $(docker exec fx apk --print-arch)"
log "version stamp: $(docker exec fx cat /usr/local/share/filex.version)"
curl -fsSL -o dl/fx.tgz "https://github.com/BRF-Tech/filex/releases/download/v$VER/filex_${VER}_linux_arm64.tar.gz"
log "runner check of the same tarball: $(echo "$SUMA  dl/fx.tgz" | sha256sum -c - 2>&1)"
mkdir -p dl/x && tar xzf dl/fx.tgz -C dl/x filex
log "binary in the container sha256 $(docker exec fx sha256sum /usr/local/bin/filex | cut -d' ' -f1) (the tarball's filex: $(sha256sum dl/x/filex | cut -d' ' -f1))"
log "file: $(file -b dl/x/filex | cut -c1-120)"
log "download dir left behind: $(docker exec fx ls -d /tmp/filex-dl 2>&1 | tail -1)"
log "modes: $(docker exec fx stat -c '%a %n' /var/lib/filex /srv/filex | tr '\n' ';')"

docker exec -d fx /bin/sh -c 'exec /bin/sh /hd/run.sh >>/tmp/filex.log 2>&1'
HC=000
for i in $(seq 1 60); do
  HC=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "$B/healthz" || true)
  [ "$HC" = 200 ] && break
  sleep 2
done
log "healthz=$HC"
PW=$(docker exec fx sed -n 's/^Password: //p' /var/lib/filex/.first-run.txt)
secret "$PW"
log "first-run file: $(docker exec fx stat -c '%a' /var/lib/filex/.first-run.txt), password length ${#PW}"
log "notice pattern on the first start gives the password: $(docker exec fx cat /tmp/filex.log | grep -oP '(?:filex login: admin / |^ +Password: +)\K\S+' | head -1 | grep -qxF -- "$PW" && echo yes || echo no)"
head -c 8388608 /dev/urandom >dl/random.bin
S1=$(sha256sum dl/random.bin | cut -d' ' -f1)
log "anonymous PROPFIND /dav/ -> $(curl -s -m 20 -X PROPFIND -H 'Depth: 1' -o /dev/null -w '%{http_code}' "$B/dav/")"
log "WebDAV PUT 8 MiB -> $(curl -s -m 60 -u "admin:$PW" -T dl/random.bin -o /dev/null -w '%{http_code}' "$B/dav/Files/random.bin")"
curl -s -m 60 -u "admin:$PW" -o dl/back.bin "$B/dav/Files/random.bin"
log "WebDAV GET back -> $([ "$(sha256sum dl/back.bin | cut -d' ' -f1)" = "$S1" ] && echo 'same sha256 as uploaded' || echo 'DIFFERENT')"
P=$(docker exec fx pidof filex)
log "memory: $(docker exec fx grep -E '^(VmRSS|VmHWM):' /proc/$P/status | tr -s ' \t' ' ' | tr '\n' ' ')"

docker restart fx >/dev/null
docker exec -d fx /bin/sh -c 'exec /bin/sh /hd/run.sh >>/tmp/filex.log 2>&1'
HC=000
for i in $(seq 1 60); do
  HC=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "$B/healthz" || true)
  [ "$HC" = 200 ] && break
  sleep 2
done
curl -s -m 60 -u "admin:$PW" -o dl/back2.bin "$B/dav/Files/random.bin"
log "after a container restart: healthz=$HC, same password works and the file is the same: $([ "$(sha256sum dl/back2.bin | cut -d' ' -f1)" = "$S1" ] && echo yes || echo no)"
docker exec fx cat /tmp/filex.log >"$OUT/filex-arm64.log"
log "log: 'First run detected' x$(grep -c 'First run detected' "$OUT/filex-arm64.log"), 'filex login: admin / ' x$(grep -c 'filex login: admin / ' "$OUT/filex-arm64.log")"
exit 0
