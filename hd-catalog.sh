#!/usr/bin/env bash
# Homedroid catalog check for filex: install from the catalog, sign in, check access,
# WebDAV round trip, share links before and after the public address is set on filex's
# panel, then restart the service, the app and the phone and check again.
set -uo pipefail
OUT="$PWD/out"
mkdir -p "$OUT" dl
L="$OUT/catalog.log"
log() { echo "[$(date -u +%T)] $*" | tee -a "$L"; }
sh1() { adb shell "$@" 2>&1 | tr -d '\r'; }
PKG=dev.homedroid
D=/data/data/dev.homedroid/files
A=$D/alpine
APK=hd/app/build/outputs/apk/debug/app-x86_64-debug.apk
CAT=hd/app/src/main/assets/apps.json
B=http://127.0.0.1:15212
SET_URL=http://192.168.1.50:5212
PW=""
TOK=""
MPW=$(openssl rand -hex 12)
HC=000
WIFI=""
WEB="$B"

secret() {
  [ -n "$1" ] || return 0
  echo "::add-mask::$1"
  printf '%s
' "$1" >>dl/secrets.txt
}

redact_all() {
  python3 redact.py "$OUT" dl/secrets.txt
  rm -f dl/req-*.http dl/resp-login.txt
}

wait_boot() {
  adb wait-for-device
  for i in $(seq 1 150); do
    [ "$(sh1 getprop sys.boot_completed)" = 1 ] && return 0
    sleep 2
  done
  return 1
}

start_service() { sh1 am start-foreground-service --user 0 -n $PKG/.ServerService "$@"; }

wait_health() {
  HC=000
  for i in $(seq 1 "${1:-100}"); do
    HC=$(curl -s -o /dev/null -m 5 -w '%{http_code}' "$B/healthz" || true)
    [ "$HC" = 200 ] && return 0
    sleep 3
  done
  return 1
}

fx_pids() { sh1 pidof filex; }

mem() {
  for p in $(fx_pids); do
    log "$1: filex pid $p $(adb exec-out cat /proc/$p/status | tr -d '\r' | grep -E '^(VmRSS|VmHWM):' | tr -s ' \t' ' ' | tr '\n' ' ')"
  done
}

ui_shot() {
  local name=$1
  sh1 uiautomator dump /sdcard/ui.xml >/dev/null
  adb exec-out cat /sdcard/ui.xml >"$OUT/$name.xml"
  adb exec-out screencap -p >"$OUT/$name.png"
  MASK_A="$PW" MASK_B="$MPW" python3 mask.py "$OUT/$name.png" "$OUT/$name.xml" | tee -a "$L"
  python3 - "$OUT/$name.xml" >"$OUT/$name.txt" <<'PY'
import sys, xml.etree.ElementTree as ET
try:
    for n in ET.parse(sys.argv[1]).getroot().iter("node"):
        t = (n.get("text") or "").strip()
        if t:
            print(t)
except Exception as e:
    print("no dump:", e)
PY
}

installed_shot() {
  sh1 am start -n $PKG/.AppsActivity >/dev/null
  sleep 5
  sh1 uiautomator dump /sdcard/ui.xml >/dev/null
  adb exec-out cat /sdcard/ui.xml >dl/ui.xml
  local xy
  xy=$(python3 tap.py dl/ui.xml Installed) && sh1 input tap $xy
  sleep 4
  ui_shot "$1"
  log "$1: filex card $(grep -m1 -E '^Port 5212' "$OUT/$1.txt"); notice shown: $(grep -c 'Web UI login: admin / ' "$OUT/$1.txt") line(s), with the first-run password: $(grep -qF -- "$PW" "$OUT/$1.txt" && echo yes || echo no)"
}

login() {
  curl -s -m 20 -H 'Content-Type: application/json' \
    -d "$(jq -n --arg p "$PW" '{email: "admin", password: $p}')" "$B/api/auth/login" | jq -r '.token // empty'
}

# A request made inside the phone (toybox nc) to the phone's own Wi-Fi address, so filex
# sees exactly what a browser on the network sends: a connection to that address and its Host.
phone_req() {
  adb push "$1" /data/local/tmp/req.http >/dev/null
  adb shell sh /data/local/tmp/req.sh /data/local/tmp/req.http "$WIFI" 5212 >"$2" 2>&1
  adb shell rm -f /data/local/tmp/req.http
}
body_of() { python3 -c 'import sys; d = open(sys.argv[1], "rb").read(); i = d.find(b"\r\n\r\n"); sys.stdout.buffer.write(d[i + 4:] if i >= 0 else b"")' "$1"; }
status_of() { head -1 "$1" | tr -d '\r'; }

phone_login() {
  local body
  body=$(jq -cn --arg p "$PW" '{email: "admin", password: $p}')
  printf 'POST /api/auth/login HTTP/1.0\r\nHost: %s:5212\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s' "$WIFI" "${#body}" "$body" >dl/req-login.http
  phone_req dl/req-login.http dl/resp-login.txt
  rm -f dl/req-login.http
  body_of dl/resp-login.txt | jq -r '.token // empty' 2>/dev/null
  rm -f dl/resp-login.txt
}

anon_meta() {
  local tok
  tok=$(jq -r '.share.token // empty' "$1" 2>/dev/null)
  [ -n "$tok" ] || { echo "no share token"; return; }
  echo "$(curl -s -m 20 -o "$1.meta" -w '%{http_code}' "$B/api/files/share/$tok") name=$(jq -r '.name // .filename // empty' "$1.meta" 2>/dev/null)"
}

share_fwd() {
  local t
  t=$(login)
  secret "$t"
  curl -s -m 20 -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -d '{"path": "Files://check/random.bin"}' \
    -o "$OUT/share-fwd-$1.json" "$B/api/files/share"
  log "share link ($2), asked at $B through adb forward: $(jq -r '.share.url // .error // .message // empty' "$OUT/share-fwd-$1.json" 2>/dev/null | head -c 200)"
  log "share link ($2), anonymous GET /api/files/share/<token> -> $(anon_meta "$OUT/share-fwd-$1.json")"
}

share_phone() {
  local t body
  t=$(phone_login)
  secret "$t"
  log "sign-in inside the phone at http://$WIFI:5212 -> $([ -n "$t" ] && echo 'token received' || echo 'REFUSED')"
  body='{"path": "Files://check/random.bin"}'
  printf 'POST /api/files/share HTTP/1.0\r\nHost: %s:5212\r\nAuthorization: Bearer %s\r\nContent-Type: application/json\r\nContent-Length: %d\r\n\r\n%s' "$WIFI" "$t" "${#body}" "$body" >dl/req-share.http
  phone_req dl/req-share.http dl/resp-share-$1.txt
  rm -f dl/req-share.http
  body_of dl/resp-share-$1.txt >"$OUT/share-phone-$1.json"
  log "share link ($2), asked inside the phone at http://$WIFI:5212: $(status_of dl/resp-share-$1.txt) -> $(jq -r '.share.url // .error // .message // empty' "$OUT/share-phone-$1.json" 2>/dev/null | head -c 200)"
  log "share link ($2), anonymous GET /api/files/share/<token> -> $(anon_meta "$OUT/share-phone-$1.json")"
}

public_address_state() {
  curl -s -m 20 "${AH[@]}" "$B/api/admin/public-address" >"$OUT/public-address-$1.json"
  log "public address ($2): $(jq -c '{url, set, source, stored}' "$OUT/public-address-$1.json" 2>/dev/null || head -c 200 "$OUT/public-address-$1.json"); capabilities public_url_configured=$(curl -s -m 20 "${AH[@]}" "$B/api/files/capabilities" | jq -r '.public_url_configured' 2>/dev/null)"
}

verify_state() {
  local tag=$1
  log "$tag: healthz=$HC filex pids=[$(fx_pids)]"
  local t
  t=$(login)
  secret "$t"
  log "$tag: sign-in as admin with the first-run password -> $([ -n "$t" ] && echo 'token received' || echo 'REFUSED')"
  curl -s -m 60 -u "admin:$PW" -o dl/back.bin "$B/dav/Files/check/random.bin"
  local s
  s=$(sha256sum dl/back.bin | cut -d' ' -f1)
  log "$tag: WebDAV GET /dav/Files/check/random.bin sha256 $s -> $([ "$s" = "$S1" ] && echo 'same as uploaded' || echo 'DIFFERENT')"
  log "$tag: on the phone: $(sh1 sha256sum $A/srv/filex/check/random.bin | cut -d' ' -f1)"
  log "$tag: member PROPFIND /dav/Files/ -> $(curl -s -m 20 -u "member@example.com:$MPW" -X PROPFIND -H 'Depth: 1' -o /dev/null -w '%{http_code}' "$B/dav/Files/")"
  curl -s -m 20 -H "Authorization: Bearer $t" -H 'Content-Type: application/json' -d '{"path": "Files://check/random.bin"}' -o dl/share-state.json "$B/api/files/share"
  log "$tag: share link $(jq -r '.share.url // .error // empty' dl/share-state.json 2>/dev/null | sed 's|/s/.*|/s/…|')"
  adb exec-out cat $D/logs/filex.log >"$OUT/filex-service.log" 2>/dev/null
  log "$tag: in the service log so far: 'First run detected' x$(grep -c 'First run detected' "$OUT/filex-service.log"), 'filex login: admin / ' x$(grep -c 'filex login: admin / ' "$OUT/filex-service.log"), notice pattern matches x$(grep -cP '(?:filex login: admin / |^ +Password: +)(\S+)' "$OUT/filex-service.log")"
  log "$tag: database and first-run file: $(sh1 ls -l $A/var/lib/filex/instance.sqlite $A/var/lib/filex/.first-run.txt | tr -s ' ' | tr '\n' ';')"
  mem "$tag"
}

trap redact_all EXIT
secret "$MPW"

adb root >/dev/null 2>&1
sleep 4
wait_boot
log "android $(sh1 getprop ro.build.version.release) sdk $(sh1 getprop ro.build.version.sdk) abi $(sh1 getprop ro.product.cpu.abi)"
log "apk: $(ls -l "$APK" | awk '{print $5, $9}')"
log "install apk: $(adb install -r "$APK" 2>&1 | tail -1)"
sh1 pm grant $PKG android.permission.POST_NOTIFICATIONS >/dev/null
sh1 cmd deviceidle whitelist +$PKG >/dev/null
sh1 svc power stayon true
sh1 input keyevent 82
sh1 wm dismiss-keyguard
sh1 am start -n $PKG/.MainActivity >/dev/null
sleep 12
adb exec-out screencap -p >"$OUT/01-homedroid.png"
log "start service: $(start_service)"
sleep 10

SUMX=$(jq -r '.[] | select(.id == "filex") | .install' "$CAT" | sed -n 's/.*x86_64).*SUM=\([0-9a-f]\{64\}\).*/\1/p')
VER=$(jq -r '.[] | select(.id == "filex") | .update.target' "$CAT")
log "catalog: filex $VER, x86_64 tarball sha256 $SUMX, env $(jq -c '.[] | select(.id == "filex") | .env' "$CAT")"
curl -fsSL -o dl/fx.tgz "https://github.com/BRF-Tech/filex/releases/download/v$VER/filex_${VER}_linux_x86_64.tar.gz"
log "runner check of the same tarball: $(echo "$SUMX  dl/fx.tgz" | sha256sum -c - 2>&1)"
tar xzf dl/fx.tgz -C dl filex
WANTBIN=$(sha256sum dl/filex | cut -d' ' -f1)

T0=$(date +%s)
log "install filex from the catalog: $(start_service -a dev.homedroid.INSTALL --es app filex)"
sleep 45
sh1 am start -n $PKG/.AppsActivity >/dev/null
sleep 4
ui_shot 02-installing
for i in $(seq 1 240); do
  sh1 test -f $D/apps/filex && break
  sleep 5
done
log "installed marker after ~$(($(date +%s) - T0))s: [$(sh1 ls $D/apps/filex)]"
log "version stamp: $(sh1 cat $A/usr/local/share/filex.version)"
log "binary on the phone sha256 $(sh1 sha256sum $A/usr/local/bin/filex | cut -d' ' -f1) (the tarball's filex: $WANTBIN)"
log "download dir left behind: $(sh1 ls -d $A/tmp/filex-dl 2>&1 | tail -1)"
log "modes: $(sh1 stat -c %a:%n $A/var/lib/filex $A/srv/filex | tr '\n' ';')"

adb forward tcp:15212 tcp:5212 >/dev/null
wait_health 120
log "healthz=$HC after ~$(($(date +%s) - T0))s from the install request"
[ "$HC" = 200 ] || { adb exec-out cat $D/logs/filex.log >"$OUT/filex-service.log"; log "filex did not come up"; ui_shot 03-failed; exit 0; }

PW=$(adb exec-out cat $A/var/lib/filex/.first-run.txt | tr -d '\r' | sed -n 's/^Password: //p')
secret "$PW"
log "first-run file: mode $(sh1 stat -c '%a' $A/var/lib/filex/.first-run.txt), password length ${#PW}"
log "files in /var/lib/filex: $(sh1 ls -A $A/var/lib/filex | tr '\n' ' ')"
adb exec-out cat $D/logs/filex.log >"$OUT/filex-service.log"
log "first start log: 'First run detected' x$(grep -c 'First run detected' "$OUT/filex-service.log"), 'Admin user created' x$(grep -c 'Admin user created' "$OUT/filex-service.log")"
log "notice pattern on the banner line gives the password: $(grep -oP '(?:filex login: admin / |^ +Password: +)\K\S+' "$OUT/filex-service.log" | head -1 | grep -qxF -- "$PW" && echo yes || echo no)"

installed_shot 03-apps-filex-installed

for p in / /admin/ /drive/; do
  log "GET $p -> $(curl -s -m 20 -o /dev/null -w '%{http_code} %{size_download}B' "$B$p")"
done
log "GET -L / -> $(curl -sL -m 20 -o "$OUT/index.html" -w '%{http_code} %{url_effective}' "$B/") title: $(grep -o '<title>[^<]*</title>' "$OUT/index.html" | head -1)"

log "anonymous PROPFIND /dav/ -> $(curl -s -m 20 -X PROPFIND -H 'Depth: 1' -o /dev/null -w '%{http_code}' "$B/dav/")"
log "anonymous GET /api/auth/me -> $(curl -s -m 20 -o /dev/null -w '%{http_code}' "$B/api/auth/me")"
log "wrong admin password over WebDAV -> $(curl -s -m 20 -u 'admin:not-the-password' -X PROPFIND -H 'Depth: 1' -o /dev/null -w '%{http_code}' "$B/dav/")"

TOK=$(login)
secret "$TOK"
log "admin sign-in: $([ -n "$TOK" ] && echo 'token received' || echo 'REFUSED')"
AH=(-H "Authorization: Bearer $TOK")
curl -s -m 20 "${AH[@]}" "$B/api/auth/me" >"$OUT/me.json"
log "me: $(jq -c '.user | {email, username, role}' "$OUT/me.json" 2>/dev/null || head -c 300 "$OUT/me.json")"
curl -s -m 20 "${AH[@]}" "$B/api/admin/storages" >"$OUT/storages.json"
log "storages: $(jq -c '[(.storages? // .)[] | {id, name, driver, rbac_enabled, read_only, config}]' "$OUT/storages.json" 2>/dev/null | head -c 800)"
curl -s -m 20 "${AH[@]}" "$B/api/files/capabilities" >"$OUT/capabilities.json"
log "capabilities: public_url_configured=$(jq -r '.public_url_configured' "$OUT/capabilities.json" 2>/dev/null) version=$(jq -r '.version // empty' "$OUT/capabilities.json" 2>/dev/null)"

C=$(curl -s -m 20 "${AH[@]}" -H 'Content-Type: application/json' -o "$OUT/user-create.json" -w '%{http_code}' \
  -d "$(jq -n --arg p "$MPW" '{email: "member@example.com", password: $p, role: "user"}')" "$B/api/admin/users")
log "admin creates member@example.com (role user) -> $C"
curl -s -m 20 -u "member@example.com:$MPW" -X PROPFIND -H 'Depth: 1' -o "$OUT/propfind-member-root.xml" "$B/dav/"
log "member PROPFIND /dav/ -> hrefs: $(grep -oiE '<[a-z]*:?href>[^<]*' "$OUT/propfind-member-root.xml" | sed 's/.*>//' | tr '\n' ' ')"
log "member PROPFIND /dav/Files/ -> $(curl -s -m 20 -u "member@example.com:$MPW" -X PROPFIND -H 'Depth: 1' -o /dev/null -w '%{http_code}' "$B/dav/Files/")"
curl -s -m 20 -u "admin:$PW" -X PROPFIND -H 'Depth: 1' -o "$OUT/propfind-admin-root.xml" "$B/dav/"
log "admin PROPFIND /dav/ -> hrefs: $(grep -oiE '<[a-z]*:?href>[^<]*' "$OUT/propfind-admin-root.xml" | sed 's/.*>//' | tr '\n' ' ')"

head -c 8388608 /dev/urandom >dl/random.bin
S1=$(sha256sum dl/random.bin | cut -d' ' -f1)
log "WebDAV MKCOL /dav/Files/check -> $(curl -s -m 20 -u "admin:$PW" -X MKCOL -o /dev/null -w '%{http_code}' "$B/dav/Files/check")"
log "WebDAV PUT 8 MiB random.bin (sha256 $S1) -> $(curl -s -m 120 -u "admin:$PW" -T dl/random.bin -o /dev/null -w '%{http_code} in %{time_total}s' "$B/dav/Files/check/random.bin")"
curl -s -m 120 -u "admin:$PW" -o dl/back.bin -w '' "$B/dav/Files/check/random.bin"
S2=$(sha256sum dl/back.bin | cut -d' ' -f1)
log "WebDAV GET back sha256 $S2 -> $([ "$S1" = "$S2" ] && echo 'same as uploaded' || echo 'DIFFERENT')"
log "WebDAV PROPFIND /dav/Files/check/ -> $(curl -s -m 20 -u "admin:$PW" -X PROPFIND -H 'Depth: 1' -o "$OUT/propfind-check.xml" -w '%{http_code}' "$B/dav/Files/check/") hrefs: $(grep -oiE '<[a-z]*:?href>[^<]*' "$OUT/propfind-check.xml" | sed 's/.*>//' | tr '\n' ' ')"
log "on the phone, Alpine /srv/filex/check/random.bin sha256 $(sh1 sha256sum $A/srv/filex/check/random.bin | cut -d' ' -f1)"
log "member GET /dav/Files/check/random.bin -> $(curl -s -m 20 -u "member@example.com:$MPW" -o /dev/null -w '%{http_code}' "$B/dav/Files/check/random.bin")"
sleep 20
curl -s -m 20 "${AH[@]}" "$B/api/files/search?q=random" >"$OUT/search.json"
log "search for 'random' (admin): $(jq -c '[(.results? // .items? // .)[]? | (.path // .name)] | .[:5]' "$OUT/search.json" 2>/dev/null | head -c 300)"

WIFI=$(sh1 ip -4 -o addr show wlan0 | awk '{print $4}' | cut -d/ -f1 | head -1)
[ -n "$WIFI" ] || WIFI=$(sh1 ip -4 -o addr | awk '$2 != "lo" {print $4}' | cut -d/ -f1 | head -1)
log "phone addresses: $(sh1 ip -4 -o addr | awk '{print $2 "=" $4}' | tr '\n' ' '); Wi-Fi address used: $WIFI"
adb push device/req.sh /data/local/tmp/req.sh >/dev/null
log "toybox nc on the phone: $(sh1 'which nc; nc --help 2>&1 | head -1')"

public_address_state unset "nothing set"
share_phone unset-phone "public address not set"
share_fwd unset-fwd "public address not set"
sleep 20
mem "idle after the transfer"

if sudo ip addr add "$WIFI/32" dev lo 2>/dev/null; then
  command -v socat >/dev/null || sudo apt-get install -y -qq socat >/dev/null 2>&1
  socat TCP-LISTEN:5212,bind="$WIFI",fork,reuseaddr TCP:127.0.0.1:15212 >/dev/null 2>&1 &
  sleep 2
  [ "$(curl -s -o /dev/null -m 5 -w '%{http_code}' "http://$WIFI:5212/healthz")" = 200 ] && WEB="http://$WIFI:5212"
fi
log "the browser opens filex at $WEB"
P_BEFORE=$(fx_pids)
if command -v google-chrome >/dev/null; then
  npm i --silent --no-audit --no-fund --prefix "$RUNNER_TEMP/pp" puppeteer-core@23 >/dev/null 2>&1
  FX_PW="$PW" NODE_PATH="$RUNNER_TEMP/pp/node_modules" node web-shot.cjs "$WEB" "$OUT" "$SET_URL" 2>&1 | tee -a "$L"
fi
public_address_state panel "after saving on the panel"
if [ "$(jq -r '.source // empty' "$OUT/public-address-panel.json" 2>/dev/null)" != panel ]; then
  log "the panel did not save it; PUT /api/admin/public-address -> $(curl -s -m 20 "${AH[@]}" -X PUT -H 'Content-Type: application/json' -d "{\"url\": \"$SET_URL\"}" -o /dev/null -w '%{http_code}' "$B/api/admin/public-address")"
  public_address_state put "after PUT"
fi
log "filex pids before saving [$P_BEFORE], after [$(fx_pids)]"
share_phone set-phone "public address saved on the panel, no restart"
share_fwd set-fwd "public address saved on the panel, no restart"

verify_state "before any restart"

P1=$(fx_pids)
log "restart the Homedroid service: $(start_service -a dev.homedroid.RESTART)"
for i in $(seq 1 60); do
  P2=$(fx_pids)
  [ -n "$P2" ] && [ "$P2" != "$P1" ] && break
  sleep 2
done
wait_health 60
log "after the service restart: old pids [$P1], new pids [$(fx_pids)]"
verify_state "after the service restart"
TOK=$(login)
secret "$TOK"
AH=(-H "Authorization: Bearer $TOK")

log "force-stop the app: $(sh1 am force-stop $PKG)"
sleep 5
log "filex pids right after force-stop: [$(fx_pids)] healthz $(curl -s -m 5 -o /dev/null -w '%{http_code}' "$B/healthz")"
log "start the service again: $(start_service)"
wait_health 100
verify_state "after force-stop and start"
installed_shot 04-apps-after-restart

if [ "${HD_REBOOT:-1}" = 1 ]; then
  log "reboot the phone"
  adb reboot
  sleep 20
  wait_boot && log "booted again" || log "did not boot again within the wait"
  adb root >/dev/null 2>&1
  sleep 5
  wait_boot
  sh1 input keyevent 82
  sh1 wm dismiss-keyguard
  adb forward tcp:15212 tcp:5212 >/dev/null
  sleep 30
  log "after reboot, before opening the app: filex pids [$(fx_pids)]"
  if [ -z "$(fx_pids)" ]; then log "start the service: $(start_service)"; fi
  wait_health 100
  verify_state "after a reboot"
  installed_shot 05-apps-after-reboot
fi

adb logcat -d >"$OUT/logcat-full.txt" 2>/dev/null
grep -iE 'avc: denied' "$OUT/logcat-full.txt" | grep -iE 'untrusted_app' >"$OUT/denials.txt"
log "SELinux denials for the app: $(wc -l <"$OUT/denials.txt")"
rm -f "$OUT/logcat-full.txt"
adb exec-out cat $D/logs/filex.log >"$OUT/filex-service.log" 2>/dev/null
exit 0
