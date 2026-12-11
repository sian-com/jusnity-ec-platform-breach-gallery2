-- 教材用の架空データベース初期化スクリプト（solution：最小権限・認証情報のハッシュ保管・追記専用の監査ログ）
-- 実在の人物・企業・住所・認証情報は一切含まない。
-- 公式発表の記載に合わせ、購入者のパスワードやクレジットカード番号の列は持たない。

CREATE ROLE lab_app WITH
    LOGIN
    PASSWORD 'lab_app_demo_pass'
    NOSUPERUSER
    NOCREATEDB
    NOCREATEROLE
    NOINHERIT
    NOREPLICATION
    NOBYPASSRLS;

REVOKE ALL ON DATABASE lab_commerce FROM PUBLIC;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT CONNECT ON DATABASE lab_commerce TO lab_app;
GRANT USAGE ON SCHEMA public TO lab_app;

CREATE TABLE lab_tenants (
    tenant_code TEXT PRIMARY KEY,
    display_name TEXT NOT NULL
);

INSERT INTO lab_tenants (tenant_code, display_name) VALUES
    ('t-alpha', '架空雑貨ショップA'),
    ('t-bravo', '架空家具ショップB');

CREATE TABLE lab_products (
    sku TEXT PRIMARY KEY,
    tenant_code TEXT NOT NULL REFERENCES lab_tenants(tenant_code),
    title TEXT NOT NULL,
    price_yen INTEGER NOT NULL
);

INSERT INTO lab_products (sku, tenant_code, title, price_yen) VALUES
    ('A-100', 't-alpha', '陶器マグカップ（架空）', 1800),
    ('A-101', 't-alpha', 'リネンコースター（架空）', 900),
    ('B-200', 't-bravo', '木製スツール（架空）', 12000);

CREATE TABLE lab_purchasers (
    purchaser_id INTEGER PRIMARY KEY,
    tenant_code TEXT NOT NULL REFERENCES lab_tenants(tenant_code),
    full_name TEXT NOT NULL,
    email TEXT NOT NULL,
    postal_address TEXT NOT NULL,
    shipping_address TEXT NOT NULL,
    phone TEXT NOT NULL
);

INSERT INTO lab_purchasers (purchaser_id, tenant_code, full_name, email, postal_address, shipping_address, phone) VALUES
    (1, 't-alpha', '山田 太郎', 'taro.yamada@example.invalid', '東京都サンプル区1-1-1', '東京都サンプル区1-1-1', '090-0000-0011'),
    (2, 't-alpha', '佐藤 花子', 'hanako.sato@example.invalid', '東京都サンプル区2-2-2', '東京都サンプル区3-3-3 サンプルビル201', '090-0000-0012'),
    (3, 't-bravo', '鈴木 一郎', 'ichiro.suzuki@example.invalid', '東京都サンプル区4-4-4', '東京都サンプル区4-4-4', '090-0000-0021'),
    (4, 't-bravo', '高橋 美咲', 'misaki.takahashi@example.invalid', '東京都サンプル区5-5-5', '東京都サンプル区6-6-6 サンプル荘102', '090-0000-0022');

CREATE TABLE lab_mail_history (
    mail_id INTEGER PRIMARY KEY,
    tenant_code TEXT NOT NULL REFERENCES lab_tenants(tenant_code),
    to_email TEXT NOT NULL,
    subject TEXT NOT NULL,
    body_text TEXT NOT NULL,
    sent_at TIMESTAMPTZ NOT NULL
);

INSERT INTO lab_mail_history (mail_id, tenant_code, to_email, subject, body_text, sent_at) VALUES
    (101, 't-alpha', 'taro.yamada@example.invalid', '【架空雑貨ショップA】ご注文確認',
     '山田 太郎 様 ご注文ありがとうございます。注文番号 LAB-A-0001 / お届け先: 東京都サンプル区1-1-1 / 陶器マグカップ（架空）×1', '2026-01-10T10:00:00+09:00'),
    (102, 't-alpha', 'hanako.sato@example.invalid', '【架空雑貨ショップA】ご注文確認',
     '佐藤 花子 様 ご注文ありがとうございます。注文番号 LAB-A-0002 / お届け先: 東京都サンプル区3-3-3 サンプルビル201', '2026-02-03T15:30:00+09:00'),
    (201, 't-bravo', 'ichiro.suzuki@example.invalid', '【架空家具ショップB】ご注文確認',
     '鈴木 一郎 様 ご注文ありがとうございます。注文番号 LAB-B-0001 / お届け先: 東京都サンプル区4-4-4 / 木製スツール（架空）×2', '2026-03-21T09:15:00+09:00'),
    (202, 't-bravo', 'misaki.takahashi@example.invalid', '【架空家具ショップB】ご注文確認',
     '高橋 美咲 様 ご注文ありがとうございます。注文番号 LAB-B-0002 / お届け先: 東京都サンプル区6-6-6 サンプル荘102', '2026-04-08T18:45:00+09:00');

-- 運用管理 API の認証情報（教材用のデモ値。平文は保管せず SHA-256 のハッシュだけを置く）
CREATE TABLE ops_credentials (
    credential_id INTEGER PRIMARY KEY,
    tenant_code TEXT REFERENCES lab_tenants(tenant_code),  -- NULL（共用の保守用）はアプリが常に拒否する
    label TEXT NOT NULL,
    token_sha256 TEXT NOT NULL UNIQUE CHECK (token_sha256 ~ '^[0-9a-f]{64}$'),
    issued_at TIMESTAMPTZ NOT NULL,
    expires_at TIMESTAMPTZ,
    revoked_at TIMESTAMPTZ
);

-- 事前計算済みの SHA-256（小文字64桁 hex）。SQL ファイルおよび DB のどちらにも平文トークンを置かない。
INSERT INTO ops_credentials (credential_id, tenant_code, label, token_sha256, issued_at, expires_at, revoked_at) VALUES
    (1, 't-alpha', 'alpha-operator', 'b4c7741a0a92ed4ab9c7be570a4d5e086914799116eaf4990a2f69829f5c79b4', '2026-01-01T00:00:00+09:00', '2099-12-31T00:00:00+09:00', NULL),
    (2, 't-bravo', 'bravo-operator', '6fe16176865a3ef95cd57e98206d3a6bcedcb879fde7c7fb5f36530edf36d5f7', '2026-01-01T00:00:00+09:00', '2099-12-31T00:00:00+09:00', NULL),
    (3, 't-alpha', 'alpha-former-contractor', 'd8bbf81ac482791078b3721496be60abdab8271500c39180754414d36f2fc2df', '2025-04-01T00:00:00+09:00', '2099-12-31T00:00:00+09:00', '2026-01-15T00:00:00+09:00'),
    (4, 't-alpha', 'alpha-temporary-2025', '503887146190badfe3bdaa6f267e83478d7db52f56a89a372f2ea83c46c5355a', '2025-01-01T00:00:00+09:00', '2025-12-31T00:00:00+09:00', NULL),
    -- 共用の保守用認証情報は失効させる（アプリ側でもテナント範囲なしの認証情報を優先して拒否する）
    (5, NULL, 'platform-shared-maintenance', '05c36d0ea74088c14cce9dd323bab201718897e2ee87e3af5132dd00a59bc8ea', '2024-01-01T00:00:00+09:00', NULL, '2026-01-15T00:00:00+09:00');

-- 運用 API の監査ログ（アプリロールは追記のみ。閲覧・更新・削除はできない）
CREATE TABLE ops_audit_logs (
    log_id SERIAL PRIMARY KEY,
    occurred_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    credential_ref TEXT NOT NULL CHECK (credential_ref ~ '^(none|unknown|cred:[0-9]+)$'),
    requested_tenant TEXT NOT NULL CHECK (requested_tenant ~ '^[a-z0-9-]{1,40}$'),
    endpoint_kind TEXT NOT NULL CHECK (endpoint_kind IN ('purchasers', 'mail_history')),
    decision TEXT NOT NULL CHECK (decision IN ('allowed', 'denied_unauthenticated', 'denied_revoked', 'denied_expired', 'denied_unscoped', 'denied_tenant_scope')),
    returned_count INTEGER NOT NULL DEFAULT 0 CHECK (returned_count >= 0)
);

REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL SEQUENCES IN SCHEMA public FROM PUBLIC;

GRANT SELECT ON lab_tenants, lab_products, lab_purchasers, lab_mail_history TO lab_app;
GRANT SELECT (credential_id, tenant_code, token_sha256, expires_at, revoked_at) ON ops_credentials TO lab_app;
GRANT INSERT (credential_ref, requested_tenant, endpoint_kind, decision, returned_count) ON ops_audit_logs TO lab_app;
GRANT USAGE ON SEQUENCE ops_audit_logs_log_id_seq TO lab_app;
