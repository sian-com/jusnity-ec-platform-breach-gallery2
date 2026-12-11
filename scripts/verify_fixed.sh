#!/usr/bin/env bash
# solution ブランチ（多層修正済み）の4層を、それぞれ独立に厳密検証する。
# 1件でも期待と違えば終了コード 1 で止まる。判定は Python の assert ではなく明示分岐で行う。
set -euo pipefail

cd "$(dirname "$0")/.."
PORT="${LAB_PORT:-23680}"
OPS_PORT="${LAB_OPS_PORT:-23681}"
SHOP_URL="http://127.0.0.1:${PORT}"
OPS_URL="http://127.0.0.1:${OPS_PORT}"
SERVICE_ID="jusnity-ec-tenant-lab"

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

fail() {
  echo "FAIL: $*" >&2
  exit 1
}

# fetch <出力ファイル> <URL> [トークン] -> HTTP ステータス（接続失敗は 000）。ヘッダーは <出力ファイル>.hdr
fetch() {
  if [[ $# -eq 3 ]]; then
    curl -s --path-as-is -m 5 -D "$1.hdr" -o "$1" -w '%{http_code}' -H "Authorization: Bearer $3" "$2" || true
  elif [[ $# -eq 2 ]]; then
    curl -s --path-as-is -m 5 -D "$1.hdr" -o "$1" -w '%{http_code}' "$2" || true
  else
    fail "fetch expects 2 or 3 arguments, got $#"
  fi
}

# expect_json <ラベル> <ファイル> <ステータス> <期待ステータス> <期待する JSON 本文（完全一致）>
expect_json() {
  [[ $# -eq 5 ]] || fail "expect_json expects 5 arguments, got $#"
  [[ "$3" == "$4" ]] || fail "$1: expected HTTP $4, got $3"
  python3 - "$2" "$5" "$1" <<'PY'
import json, pathlib, sys
try:
    got = json.loads(pathlib.Path(sys.argv[1]).read_text(encoding="utf-8"))
except Exception as e:
    print(f"FAIL: {sys.argv[3]}: response is not JSON ({e})", file=sys.stderr)
    sys.exit(1)
want = json.loads(sys.argv[2])
if got != want:
    print(f"FAIL: {sys.argv[3]}: body {got!r} != {want!r}", file=sys.stderr)
    sys.exit(1)
PY
}

# expect_list <ラベル> <ファイル> <ステータス> <tenant> <列名> <期待値をカンマ区切り>
expect_list() {
  [[ $# -eq 6 ]] || fail "expect_list expects 6 arguments, got $#"
  [[ "$3" == "200" ]] || fail "$1: expected HTTP 200, got $3"
  grep -qi '^cache-control: no-store' "$2.hdr" || fail "$1: missing Cache-Control: no-store"
  python3 - "$2" "$4" "$5" "$6" "$1" <<'PY'
import json, pathlib, sys
path, tenant, col, want_csv, label = sys.argv[1:6]
try:
    d = json.loads(pathlib.Path(path).read_text(encoding="utf-8"))
except Exception as e:
    print(f"FAIL: {label}: response is not JSON ({e})", file=sys.stderr)
    sys.exit(1)
want = want_csv.split(",")
items = d.get("items") if isinstance(d, dict) else None
if d.get("tenant") != tenant or not isinstance(items, list) or d.get("count") != len(want):
    print(f"FAIL: {label}: unexpected envelope tenant={d.get('tenant')} count={d.get('count')}", file=sys.stderr)
    sys.exit(1)
got = [str(x.get(col)) for x in items]
if got != want:
    print(f"FAIL: {label}: {col} {got} != {want}", file=sys.stderr)
    sys.exit(1)
PY
}

echo "=== [0] Waiting for ${SERVICE_ID} hardened-solution (${SHOP_URL}/ready and ${OPS_URL}/ops/healthz) ==="
ready_ok=0
for _ in $(seq 1 40); do
  shop="$(curl -fsS -m 2 "${SHOP_URL}/ready" 2>/dev/null || true)"
  ops="$(curl -fsS -m 2 "${OPS_URL}/ops/healthz" 2>/dev/null || true)"
  if printf '%s' "$shop" | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")=="jusnity-ec-tenant-lab" and d.get("variant")=="hardened-solution" and d.get("products_seeded")==3 else 1)' 2>/dev/null \
    && printf '%s' "$ops" | python3 -c 'import sys,json; d=json.load(sys.stdin); sys.exit(0 if d.get("service")=="jusnity-ec-tenant-lab" and d.get("entry")=="ops" else 1)' 2>/dev/null; then
    ready_ok=1
    break
  fi
  sleep 1
done
[[ "$ready_ok" -eq 1 ]] || fail "${SERVICE_ID} (hardened-solution) did not become ready on ${SHOP_URL} / ${OPS_URL} (another service on the port?)"

start_max_id="$(docker compose exec -T db psql -U postgres -d lab_commerce -t -A -c "SELECT coalesce(max(log_id), 0) FROM ops_audit_logs;")"
[[ "$start_max_id" =~ ^[0-9]+$ ]] || fail "could not read ops_audit_logs max id (got '${start_max_id}')"

echo "=== [1] Layer 1: tenant scope of the operator credential is enforced (via ops entry ${OPS_URL}) ==="
P="${OPS_URL}/ops/api/tenants"
code="$(fetch "$TMP_DIR/1a" "${P}/t-alpha/purchasers" labops_alpha_active)"
expect_list "alpha->alpha purchasers" "$TMP_DIR/1a" "$code" t-alpha full_name "山田 太郎,佐藤 花子"
code="$(fetch "$TMP_DIR/1b" "${P}/t-alpha/mail-history" labops_alpha_active)"
expect_list "alpha->alpha mail-history" "$TMP_DIR/1b" "$code" t-alpha mail_id "101,102"
code="$(fetch "$TMP_DIR/1c" "${P}/t-bravo/purchasers" labops_bravo_active)"
expect_list "bravo->bravo purchasers" "$TMP_DIR/1c" "$code" t-bravo full_name "鈴木 一郎,高橋 美咲"
FORBID='{"detail": "forbidden_tenant_scope"}'
code="$(fetch "$TMP_DIR/1d" "${P}/t-bravo/purchasers" labops_alpha_active)"
expect_json "alpha->bravo purchasers" "$TMP_DIR/1d" "$code" 403 "$FORBID"
code="$(fetch "$TMP_DIR/1e" "${P}/t-bravo/mail-history" labops_alpha_active)"
expect_json "alpha->bravo mail-history" "$TMP_DIR/1e" "$code" 403 "$FORBID"
code="$(fetch "$TMP_DIR/1f" "${P}/t-alpha/purchasers" labops_bravo_active)"
expect_json "bravo->alpha purchasers" "$TMP_DIR/1f" "$code" 403 "$FORBID"
code="$(fetch "$TMP_DIR/1g" "${P}/t-zzz/purchasers" labops_alpha_active)"
expect_json "alpha->non-existent tenant" "$TMP_DIR/1g" "$code" 403 "$FORBID"
code="$(fetch "$TMP_DIR/1h" "${P}/T-BRAVO/purchasers" labops_alpha_active)"
expect_json "alpha->upper-case tenant" "$TMP_DIR/1h" "$code" 403 "$FORBID"
echo "PASS [1]: own-tenant reads return exactly the expected rows; cross-tenant / unknown / case-variant tenants are 403 with an identical body."

echo "=== [2] Layer 2: credential lifecycle (revoked / expired / shared) and hashed storage ==="
AUTHREQ='{"detail": "authentication_required"}'
code="$(fetch "$TMP_DIR/2a" "${P}/t-alpha/purchasers")"
expect_json "no credential" "$TMP_DIR/2a" "$code" 401 "$AUTHREQ"
code="$(fetch "$TMP_DIR/2b" "${P}/t-alpha/purchasers" invalid_token_xyz)"
expect_json "unknown credential" "$TMP_DIR/2b" "$code" 401 "$AUTHREQ"
code="$(fetch "$TMP_DIR/2c" "${P}/t-alpha/purchasers" labops_alpha_revoked)"
expect_json "revoked credential" "$TMP_DIR/2c" "$code" 401 "$AUTHREQ"
code="$(fetch "$TMP_DIR/2d" "${P}/t-alpha/purchasers" labops_alpha_expired)"
expect_json "expired credential" "$TMP_DIR/2d" "$code" 401 "$AUTHREQ"
code="$(fetch "$TMP_DIR/2e" "${P}/t-alpha/purchasers" labops_platform_shared)"
expect_json "shared credential -> t-alpha" "$TMP_DIR/2e" "$code" 401 "$AUTHREQ"
code="$(fetch "$TMP_DIR/2f" "${P}/t-bravo/mail-history" labops_platform_shared)"
expect_json "shared credential -> t-bravo" "$TMP_DIR/2f" "$code" 401 "$AUTHREQ"
docker compose exec -T db pg_dump -U postgres -d lab_commerce --data-only > "$TMP_DIR/dump.sql"
grep -q "COPY public.ops_credentials" "$TMP_DIR/dump.sql" || fail "pg_dump did not contain ops_credentials data (dump failed?)"
if grep -q "labops_" "$TMP_DIR/dump.sql"; then
  fail "plaintext operator credential found in the database dump"
fi
hashed="$(docker compose exec -T db psql -U postgres -d lab_commerce -t -A -c "SELECT count(*) FROM ops_credentials WHERE token_sha256 ~ '^[0-9a-f]{64}\$';")"
[[ "$hashed" == "5" ]] || fail "expected 5 SHA-256 credential hashes, got '${hashed}'"
echo "PASS [2]: no/unknown/revoked/expired/shared credentials are 401; the database holds only SHA-256 hashes (no plaintext)."

echo "=== [3] Layer 3: the ops API is unreachable from the storefront entry (${SHOP_URL}); normal paths still work ==="
for path in \
  "/ops/api/tenants/t-alpha/purchasers" \
  "//ops/api/tenants/t-alpha/purchasers" \
  "/ops%2Fapi/tenants/t-alpha/purchasers" \
  "/./ops/api/tenants/t-alpha/purchasers" \
  "/shop/../ops/api/tenants/t-alpha/purchasers" \
  "/%6Fps/api/tenants/t-alpha/purchasers" \
  "/ops/api/tenants/t-alpha/mail-history" \
  "/ops/healthz" \
  "/ops"; do
  code="$(fetch "$TMP_DIR/3x" "${SHOP_URL}${path}" labops_alpha_active)"
  [[ "$code" == "404" ]] || fail "storefront ${path}: expected 404, got ${code}"
  if grep -qE "山田 太郎|taro.yamada@example.invalid|LAB-A-0001|jusnity-ec-tenant-lab" "$TMP_DIR/3x"; then
    fail "storefront ${path}: ops data leaked in the 404 body"
  fi
done
code="$(fetch "$TMP_DIR/3a" "${SHOP_URL}/api/products?tenant=t-alpha")"
[[ "$code" == "200" ]] && grep -qF '"A-101"' "$TMP_DIR/3a" || fail "storefront /api/products did not return t-alpha products (code=${code})"
code="$(fetch "$TMP_DIR/3b" "${SHOP_URL}/")"
[[ "$code" == "200" ]] && grep -qF 'B-200' "$TMP_DIR/3b" || fail "storefront / did not render products (code=${code})"
code="$(fetch "$TMP_DIR/3c" "${OPS_URL}/api/products?tenant=t-alpha")"
[[ "$code" == "404" ]] || fail "ops entry should serve only /ops/ (got ${code} for /api/products)"
code="$(fetch "$TMP_DIR/3d" "${SHOP_URL}/openapi.json")"
[[ "$code" == "404" ]] || fail "expected /openapi.json to be disabled (404), got ${code}"

api_cid="$(docker compose ps -q api)"
db_cid="$(docker compose ps -q db)"
gw_cid="$(docker compose ps -q gateway)"
[[ -n "$api_cid" && -n "$db_cid" && -n "$gw_cid" ]] || fail "could not resolve container ids for api/db/gateway"
python3 - "$api_cid" "$db_cid" "$gw_cid" "$PORT" "$OPS_PORT" <<'PY'
import json, subprocess, sys
api_cid, db_cid, gw_cid, port, ops_port = sys.argv[1:6]

def inspect(cid, fmt):
    return json.loads(subprocess.check_output(["docker", "inspect", "-f", fmt, cid], text=True))

for name, cid in (("api", api_cid), ("db", db_cid)):
    published = {k: v for k, v in inspect(cid, "{{json .NetworkSettings.Ports}}").items() if v}
    if published:
        print(f"FAIL: {name} publishes host ports: {published}", file=sys.stderr)
        sys.exit(1)
gw = {k: v for k, v in inspect(gw_cid, "{{json .NetworkSettings.Ports}}").items() if v}
want = {"8080/tcp": port, "8081/tcp": ops_port}
if set(gw) != set(want):
    print(f"FAIL: gateway publishes unexpected ports: {gw}", file=sys.stderr)
    sys.exit(1)
for k, hp in want.items():
    b = gw[k]
    if len(b) != 1 or b[0].get("HostIp") != "127.0.0.1" or b[0].get("HostPort") != hp:
        print(f"FAIL: gateway {k} is not bound strictly to 127.0.0.1:{hp}: {b}", file=sys.stderr)
        sys.exit(1)
db_nets = list(inspect(db_cid, "{{json .NetworkSettings.Networks}}").keys())
if len(db_nets) != 1:
    print(f"FAIL: db should be attached only to the internal backend network: {db_nets}", file=sys.stderr)
    sys.exit(1)
internal = subprocess.check_output(["docker", "network", "inspect", "-f", "{{.Internal}}", db_nets[0]], text=True).strip()
if internal != "true":
    print(f"FAIL: db network {db_nets[0]} is not internal", file=sys.stderr)
    sys.exit(1)
PY
pid1_uid="$(docker compose exec -T api python3 -c 'print([l.split()[1] for l in open("/proc/1/status").read().splitlines() if l.startswith("Uid:")][0])')"
[[ "$pid1_uid" =~ ^[0-9]+$ && "$pid1_uid" != "0" ]] || fail "api PID 1 runs as root or uid unreadable (uid='${pid1_uid}')"
echo "PASS [3]: 9 storefront /ops variants are 404 with no data; storefront and ops entries work; only 127.0.0.1 gateway ports are published; db is on an internal network; api runs as uid ${pid1_uid}."

echo "=== [4] Layer 4: 1-to-1 audit rows for the 14 ops requests above, no secrets/PII, append-only for the app role ==="
docker compose exec -T db psql -U postgres -d lab_commerce -t -A \
  -c "SELECT coalesce(json_agg(t ORDER BY t.log_id)::text, '[]') FROM (SELECT log_id, credential_ref, requested_tenant, endpoint_kind, decision, returned_count FROM ops_audit_logs WHERE log_id > ${start_max_id}) t;" \
  > "$TMP_DIR/audit.json"
python3 - "$TMP_DIR/audit.json" <<'PY'
import json, pathlib, sys
raw = pathlib.Path(sys.argv[1]).read_text(encoding="utf-8").strip() or "[]"
try:
    rows = json.loads(raw)
except Exception as e:
    print(f"FAIL: could not parse audit rows ({e}): {raw[:300]}", file=sys.stderr)
    sys.exit(1)
expected = [
    ("cred:1", "t-alpha", "purchasers", "allowed", 2),
    ("cred:1", "t-alpha", "mail_history", "allowed", 2),
    ("cred:2", "t-bravo", "purchasers", "allowed", 2),
    ("cred:1", "t-bravo", "purchasers", "denied_tenant_scope", 0),
    ("cred:1", "t-bravo", "mail_history", "denied_tenant_scope", 0),
    ("cred:2", "t-alpha", "purchasers", "denied_tenant_scope", 0),
    ("cred:1", "t-zzz", "purchasers", "denied_tenant_scope", 0),
    ("cred:1", "invalid", "purchasers", "denied_tenant_scope", 0),
    ("none", "t-alpha", "purchasers", "denied_unauthenticated", 0),
    ("unknown", "t-alpha", "purchasers", "denied_unauthenticated", 0),
    ("cred:3", "t-alpha", "purchasers", "denied_revoked", 0),
    ("cred:4", "t-alpha", "purchasers", "denied_expired", 0),
    ("cred:5", "t-alpha", "purchasers", "denied_unscoped", 0),
    ("cred:5", "t-bravo", "mail_history", "denied_unscoped", 0),
]
actual = [(r["credential_ref"], r["requested_tenant"], r["endpoint_kind"], r["decision"], r["returned_count"]) for r in rows]
if actual != expected:
    print(f"FAIL: audit rows mismatch\nexpected ({len(expected)}): {expected}\nactual   ({len(actual)}): {actual}", file=sys.stderr)
    sys.exit(1)
for secret in ("labops_", "invalid_token", "山田 太郎", "佐藤 花子", "鈴木 一郎", "@example.invalid", "090-0000-", "サンプル区"):
    if secret in raw:
        print(f"FAIL: sensitive value '{secret}' was written to ops_audit_logs", file=sys.stderr)
        sys.exit(1)
print(f"audit rows matched 1-to-1: {len(actual)}")
PY
docker compose exec -T api python3 - <<'PY'
import os, sys, psycopg

queries = [
    ("audit_delete", "DELETE FROM ops_audit_logs"),
    ("audit_update", "UPDATE ops_audit_logs SET decision = 'allowed'"),
    ("audit_truncate", "TRUNCATE ops_audit_logs"),
    ("audit_select", "SELECT * FROM ops_audit_logs LIMIT 1"),
    ("cred_unrevoke", "UPDATE ops_credentials SET revoked_at = NULL"),
    ("cred_insert", "INSERT INTO ops_credentials (credential_id, tenant_code, label, token_sha256, issued_at) VALUES (99, 't-alpha', 'x', repeat('a', 64), now())"),
    ("purchaser_delete", "DELETE FROM lab_purchasers"),
    ("cred_label_select", "SELECT label FROM ops_credentials LIMIT 1"),
]
with psycopg.connect(os.environ["DATABASE_URL"], autocommit=True) as conn:
    sup = conn.execute("SELECT usesuper FROM pg_user WHERE usename = current_user").fetchone()[0]
    if sup is not False:
        print("FAIL: app DB role is still SUPERUSER", file=sys.stderr)
        sys.exit(1)
    for label, sql in queries:
        try:
            with conn.transaction():
                conn.execute(sql)
                raise RuntimeError("unexpected success")
        except psycopg.Error as exc:
            if exc.sqlstate != "42501":
                print(f"FAIL: {label} failed with unexpected sqlstate={exc.sqlstate}", file=sys.stderr)
                sys.exit(1)
        except RuntimeError:
            print(f"FAIL: {label} unexpectedly succeeded", file=sys.stderr)
            sys.exit(1)
print(f"app role privilege checks: {len(queries)} operations denied with 42501")
PY
echo "PASS [4]: 14 audit rows matched 1-to-1 without tokens or PII; the app role is non-superuser and cannot read/alter/erase audit rows or credentials."

echo "ALL FIXED VERIFICATION CHECKS PASSED"
