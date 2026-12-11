-- 教材用の架空データベース初期化スクリプト（main：脆弱な構成）
-- 実在の人物・企業・住所・認証情報は一切含まない。
-- 公式発表の記載に合わせ、購入者のパスワードやクレジットカード番号の列は持たない。

CREATE ROLE lab_app WITH SUPERUSER LOGIN PASSWORD 'lab_app_demo_pass';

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

-- 運用管理 API の認証情報（教材用のデモ値。平文のまま保管している＝不備）
CREATE TABLE ops_credentials (
    credential_id INTEGER PRIMARY KEY,
    tenant_code TEXT REFERENCES lab_tenants(tenant_code),  -- NULL はテナント範囲を持たない共用の保守用
    label TEXT NOT NULL,
    token_plain TEXT NOT NULL UNIQUE,
    issued_at TIMESTAMPTZ NOT NULL,
    expires_at TIMESTAMPTZ,
    revoked_at TIMESTAMPTZ
);

INSERT INTO ops_credentials (credential_id, tenant_code, label, token_plain, issued_at, expires_at, revoked_at) VALUES
    (1, 't-alpha', 'alpha-operator', 'labops_alpha_active', '2026-01-01T00:00:00+09:00', '2099-12-31T00:00:00+09:00', NULL),
    (2, 't-bravo', 'bravo-operator', 'labops_bravo_active', '2026-01-01T00:00:00+09:00', '2099-12-31T00:00:00+09:00', NULL),
    (3, 't-alpha', 'alpha-former-contractor', 'labops_alpha_revoked', '2025-04-01T00:00:00+09:00', '2099-12-31T00:00:00+09:00', '2026-01-15T00:00:00+09:00'),
    (4, 't-alpha', 'alpha-temporary-2025', 'labops_alpha_expired', '2025-01-01T00:00:00+09:00', '2025-12-31T00:00:00+09:00', NULL),
    (5, NULL, 'platform-shared-maintenance', 'labops_platform_shared', '2024-01-01T00:00:00+09:00', NULL, NULL);

-- 運用 API の監査ログ（main ではアプリから一切書き込まれない）
CREATE TABLE ops_audit_logs (
    log_id SERIAL PRIMARY KEY,
    occurred_at TIMESTAMPTZ NOT NULL DEFAULT NOW(),
    credential_ref TEXT NOT NULL,
    requested_tenant TEXT NOT NULL,
    endpoint_kind TEXT NOT NULL,
    decision TEXT NOT NULL,
    returned_count INTEGER NOT NULL DEFAULT 0
);
