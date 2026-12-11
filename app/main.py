"""教材用のマルチテナント EC 基盤（架空）。solution ブランチ＝多層修正済みの構成。

- 店舗サイト（ストアフロント）：/ 、/api/products
- 運用管理 API（オペレーション用）：/ops/api/tenants/{tenant_code}/...

修正の層：
  層1 アクセス制御   ：認証情報のテナント範囲と要求テナントを照合する（check_tenant_scope）
  層2 認証情報の管理 ：ハッシュ照合・失効・期限・テナント範囲なしの共用認証情報を拒否（authenticate_ops）
  層3 運用経路       ：公開入口からの /ops/ 遮断（gateway/nginx.conf）
  層4 監査記録       ：許可・拒否を ops_audit_logs に追記（record_audit）＋DB ロールの最小権限（db/init.sql）
"""
import hashlib
import html
import logging
import os
import re
from typing import Optional

import psycopg
from fastapi import FastAPI, Header, Query, Request
from fastapi.responses import HTMLResponse, JSONResponse
from psycopg.rows import dict_row

DATABASE_URL = os.environ["DATABASE_URL"]
SERVICE_ID = "jusnity-ec-tenant-lab"
TENANT_RE = re.compile(r"^[a-z0-9-]{1,40}$")

logger = logging.getLogger("lab_commerce")
app = FastAPI(title="Demo Multi-tenant Commerce Platform", docs_url=None, redoc_url=None, openapi_url=None)

NO_STORE = {"Cache-Control": "no-store"}


@app.exception_handler(psycopg.Error)
async def handle_db_error(_request: Request, exc: psycopg.Error):
    # 詳細（SQL・接続文字列）はクライアントへ返さない
    logger.error("database error sqlstate=%s", getattr(exc, "sqlstate", "unknown"))
    return JSONResponse(status_code=500, content={"detail": "internal_server_error"})


def get_conn():
    return psycopg.connect(DATABASE_URL, row_factory=dict_row)


@app.get("/ready")
def ready():
    with get_conn() as conn:
        n = conn.execute("SELECT count(*) AS n FROM lab_products").fetchone()["n"]
    return {"service": SERVICE_ID, "variant": "hardened-solution", "products_seeded": n}


# ---------------------------------------------------------------- storefront

@app.get("/", response_class=HTMLResponse)
def storefront_home():
    with get_conn() as conn:
        rows = conn.execute(
            "SELECT t.display_name, p.sku, p.title, p.price_yen "
            "FROM lab_products p JOIN lab_tenants t USING (tenant_code) ORDER BY p.sku"
        ).fetchall()
    items = "".join(
        f"<li>{html.escape(r['display_name'])} / {html.escape(r['sku'])} {html.escape(r['title'])} "
        f"{r['price_yen']}円</li>"
        for r in rows
    )
    return f"<!doctype html><meta charset='utf-8'><title>Demo Commerce</title><h1>架空ECモール（教材）</h1><ul>{items}</ul>"


@app.get("/api/products")
def storefront_products(tenant: str = Query(..., max_length=40)):
    with get_conn() as conn:
        rows = conn.execute(
            "SELECT sku, title, price_yen FROM lab_products WHERE tenant_code = %s ORDER BY sku",
            (tenant,),
        ).fetchall()
    return {"tenant": tenant, "count": len(rows), "items": rows}


# ---------------------------------------------------------------- ops API

@app.get("/ops/healthz")
def ops_healthz():
    return {"service": SERVICE_ID, "entry": "ops"}


def record_audit(conn, credential_ref: str, requested_tenant: str, endpoint_kind: str, decision: str, returned_count: int) -> None:
    """層4：運用 API の許可・拒否を追記する。トークン値や個人情報は書かない。"""
    conn.execute(
        "INSERT INTO ops_audit_logs (credential_ref, requested_tenant, endpoint_kind, decision, returned_count) "
        "VALUES (%s, %s, %s, %s, %s)",
        (credential_ref, requested_tenant, endpoint_kind, decision, returned_count),
    )
    conn.commit()


def authenticate_ops(conn, authorization: Optional[str]) -> tuple[Optional[dict], str, str]:
    """層2：運用認証情報を照合する。戻り値は (認証情報, 監査用の参照名, 判定)。"""
    if not authorization or not authorization.startswith("Bearer "):
        return None, "none", "denied_unauthenticated"
    token = authorization.removeprefix("Bearer ").strip()
    if not token or len(token) > 128:
        return None, "none", "denied_unauthenticated"
    token_sha256 = hashlib.sha256(token.encode("utf-8")).hexdigest()
    cred = conn.execute(
        "SELECT credential_id, tenant_code, "
        "       (revoked_at IS NOT NULL) AS is_revoked, "
        "       (expires_at IS NULL OR expires_at <= now()) AS is_expired "
        "FROM ops_credentials WHERE token_sha256 = %s",
        (token_sha256,),
    ).fetchone()
    if cred is None:
        return None, "unknown", "denied_unauthenticated"
    ref = f"cred:{cred['credential_id']}"
    # [L2-LIFECYCLE-BEGIN]
    if cred["is_revoked"]:
        return None, ref, "denied_revoked"
    if cred["is_expired"]:
        return None, ref, "denied_expired"
    if cred["tenant_code"] is None:
        return None, ref, "denied_unscoped"
    # [L2-LIFECYCLE-END]
    return cred, ref, "allowed"


def check_tenant_scope(cred: dict, tenant_code: str) -> bool:
    """層1：認証情報のテナント範囲と要求テナントが一致するときだけ True。"""
    return cred["tenant_code"] is not None and cred["tenant_code"] == tenant_code  # [L1-SCOPE]


def deny(status: int) -> JSONResponse:
    detail = "authentication_required" if status == 401 else "forbidden_tenant_scope"
    return JSONResponse(status_code=status, content={"detail": detail}, headers=NO_STORE)


def ops_fetch(tenant_code: str, authorization: Optional[str], endpoint_kind: str, sql: str):
    requested = tenant_code if TENANT_RE.fullmatch(tenant_code) else "invalid"
    with get_conn() as conn:
        cred, ref, decision = authenticate_ops(conn, authorization)
        if cred is None:
            record_audit(conn, ref, requested, endpoint_kind, decision, 0)
            return deny(401)
        if not check_tenant_scope(cred, tenant_code):
            # 他テナント・存在しないテナントは同じ 403 を返す（テナントの列挙を防ぐ）
            record_audit(conn, ref, requested, endpoint_kind, "denied_tenant_scope", 0)
            return deny(403)
        rows = conn.execute(sql, (tenant_code,)).fetchall()
        record_audit(conn, ref, requested, endpoint_kind, "allowed", len(rows))
    body = {"tenant": tenant_code, "count": len(rows), "items": rows}
    return JSONResponse(content=_jsonable(body), headers=NO_STORE)


def _jsonable(obj):
    if isinstance(obj, dict):
        return {k: _jsonable(v) for k, v in obj.items()}
    if isinstance(obj, list):
        return [_jsonable(v) for v in obj]
    if hasattr(obj, "isoformat"):
        return obj.isoformat()
    return obj


@app.get("/ops/api/tenants/{tenant_code}/purchasers")
def ops_purchasers(tenant_code: str, authorization: Optional[str] = Header(None)):
    return ops_fetch(
        tenant_code, authorization, "purchasers",
        "SELECT purchaser_id, full_name, email, postal_address, shipping_address, phone "
        "FROM lab_purchasers WHERE tenant_code = %s ORDER BY purchaser_id",
    )


@app.get("/ops/api/tenants/{tenant_code}/mail-history")
def ops_mail_history(tenant_code: str, authorization: Optional[str] = Header(None)):
    return ops_fetch(
        tenant_code, authorization, "mail_history",
        "SELECT mail_id, to_email, subject, body_text, sent_at "
        "FROM lab_mail_history WHERE tenant_code = %s ORDER BY mail_id",
    )
