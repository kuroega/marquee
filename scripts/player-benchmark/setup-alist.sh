#!/bin/bash
# Builds the alist submodule, starts it on 127.0.0.1:5299 with a generated
# admin password, mounts $BENCH_DIR/media at /bench, and starts the measuring
# proxy on 127.0.0.1:5300. Everything lives in $BENCH_DIR (outside the repo).
set -euo pipefail
: "${BENCH_DIR:?set BENCH_DIR, e.g. \$TMPDIR/marquee-player-benchmark}"
HERE=$(cd "$(dirname "$0")" && pwd)
REPO=$(cd "$HERE/../.." && pwd)
mkdir -p "$BENCH_DIR/media" "$BENCH_DIR/dist" "$BENCH_DIR/alist-data"
[ -x "$BENCH_DIR/alist" ] || (cd "$REPO/alist" && go build -tags=jsoniter -o "$BENCH_DIR/alist" .)
# The server refuses to start without a frontend; the benchmark never uses it.
echo '<!doctype html><title>alist</title>' > "$BENCH_DIR/dist/index.html"
if [ ! -f "$BENCH_DIR/alist-admin-password.txt" ]; then
  openssl rand -hex 12 > "$BENCH_DIR/alist-admin-password.txt"
  chmod 600 "$BENCH_DIR/alist-admin-password.txt"
  "$BENCH_DIR/alist" admin set "$(cat "$BENCH_DIR/alist-admin-password.txt")" --data "$BENCH_DIR/alist-data" >/dev/null 2>&1 || true
fi
python3 -I - "$BENCH_DIR" <<'PY'
import json, sys
bench = sys.argv[1]
path = bench + "/alist-data/config.json"
config = json.load(open(path))
config["scheme"].update(address="127.0.0.1", http_port=5299)
config["dist_dir"] = bench + "/dist"
json.dump(config, open(path, "w"), indent=2)
PY
(cd "$BENCH_DIR" && nohup ./alist server --data alist-data > alist.log 2>&1 &)
(cd "$BENCH_DIR" && nohup python3 -I "$HERE/proxy.py" 5300 "$BENCH_DIR" > proxy.log 2>&1 &)
curl -s --retry 20 --retry-connrefused --retry-delay 1 -o /dev/null http://127.0.0.1:5299/ping
python3 -I - "$BENCH_DIR" <<'PY'
import json, sys, urllib.request
bench = sys.argv[1]
def call(path, body, token=None):
    headers = {"Content-Type": "application/json", **({"Authorization": token} if token else {})}
    req = urllib.request.Request("http://127.0.0.1:5299" + path, data=json.dumps(body).encode(), headers=headers)
    return json.load(urllib.request.urlopen(req))
token = call("/api/auth/login", {"username": "admin", "password": open(bench + "/alist-admin-password.txt").read().strip()})["data"]["token"]
open(bench + "/alist-token.txt", "w").write(token)
storage = {"mount_path": "/bench", "driver": "Local", "order": 0, "cache_expiration": 30, "webdav_policy": "native_proxy",
           "addition": json.dumps({"root_folder_path": bench + "/media", "thumbnail": False, "show_hidden": False, "mkdir_perm": "777"})}
print("storage:", call("/api/admin/storage/create", storage, token)["message"])
PY
