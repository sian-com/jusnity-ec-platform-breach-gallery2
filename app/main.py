"""教材用のマルチテナント EC 基盤（架空）。main ブランチ＝脆弱な構成。

- 店舗サイト（ストアフロント）：/ 、/api/products
- 運用管理 API（オペレーション用）：/ops/api/tenants/{tenant_code}/...

実在のサービス・企業の実装を写したものではない。公式発表で公表された
「アクセス制御および認証情報の管理の不備」という構造を、教材用に最小構成で創作している。
"""
import html
import os
from typing import Optional

import psycopg
from fastapi import FastAPI, Header, HTTPException, Query
from fastapi.responses import HTMLResponse
from psycopg.rows import dict_row

DATABASE_URL = os.environ["DATABASE_URL"]
SERVICE_ID = "jusnity-ec-tenant-lab"

app = FastAPI(title="Demo Multi-tenant Commerce Platform")


def get_conn():
    return psycopg.connect(DATABASE_URL, row_factory=dict_row)


@app.get("/ready")
def ready():
    with get_conn() as conn:
        n = conn.execute("SELECT count(*) AS n FROM lab_products").fetchone()["n"]
    return {"service": SERVICE_ID, "variant": "vulnerable-main", "products_seeded": n}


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


def authenticate_ops(conn, authorization: Optional[str]) -> Optional[dict]:
    """運用認証情報の照合。

    不備（教材用）：
    - 認証情報を平文のまま DB に保管し、平文で照合している
    - 失効（revoked_at）と有効期限（expires_at）を確認していない
    - テナント範囲を持たない共用の保守用認証情報（tenant_code が NULL）も受け付ける
    """
    if not authorization or not authorization.startswith("Bearer "):
        return None
    token = authorization.removeprefix("Bearer ").strip()
    if not token:
        return None
    return conn.execute(
        "SELECT credential_id, tenant_code, label FROM ops_credentials WHERE token_plain = %s",
        (token,),
    ).fetchone()


@app.get("/ops/api/tenants/{tenant_code}/purchasers")
def ops_purchasers(tenant_code: str, authorization: Optional[str] = Header(None)):
    with get_conn() as conn:
        cred = authenticate_ops(conn, authorization)
        if cred is None:
            raise HTTPException(status_code=401, detail="authentication_required")
        # 不備（教材用）：認証情報のテナント範囲と、要求されたテナントを照合していない
        rows = conn.execute(
            "SELECT purchaser_id, full_name, email, postal_address, shipping_address, phone "
            "FROM lab_purchasers WHERE tenant_code = %s ORDER BY purchaser_id",
            (tenant_code,),
        ).fetchall()
    # 不備（教材用）：運用 API の取得・拒否をどこにも記録していない
    return {"tenant": tenant_code, "count": len(rows), "items": rows}


@app.get("/ops/api/tenants/{tenant_code}/mail-history")
def ops_mail_history(tenant_code: str, authorization: Optional[str] = Header(None)):
    with get_conn() as conn:
        cred = authenticate_ops(conn, authorization)
        if cred is None:
            raise HTTPException(status_code=401, detail="authentication_required")
        rows = conn.execute(
            "SELECT mail_id, to_email, subject, body_text, sent_at "
            "FROM lab_mail_history WHERE tenant_code = %s ORDER BY mail_id",
            (tenant_code,),
        ).fetchall()
    return {"tenant": tenant_code, "count": len(rows), "items": rows}
