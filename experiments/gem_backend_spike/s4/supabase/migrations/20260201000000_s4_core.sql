-- M2C-S4 STAGING CANDIDATE 1/4 — schemas, least-privilege role, core tables, ledger protection.
-- Derived from the tested S2/S2.1 migrations. NOT applied to any hosted project. Synthetic data only.
-- Deliberately ABSENT (vs the experiment): fixed passwords, login roles with passwords, the emu_auth emulation, debug objects,
-- the non-atomic legacy recovery path, svc_read_* RLS policies, table grants to API roles.
-- Every statement is forward-only; the rehearsal rollback lives OUTSIDE supabase/migrations (s4/rollback/s4_down.sql).
create schema gem;   -- tables. No API role has any privilege here.
create schema app;   -- privileged SECURITY DEFINER functions. Only gem_edge may execute (and only a reviewed subset).
create schema api;   -- the ONLY schema exposed through PostgREST: three authenticated RPCs.

-- The Edge Functions' database identity. NOLOGIN here: a migration must never carry a password. The owner enables login with a
-- generated secret in a separate un-versioned step (tools/provision_local.py locally; runbook for hosted).
do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'gem_edge') then
    create role gem_edge nologin noinherit nosuperuser nocreatedb nocreaterole nobypassrls;
  end if;
end $$;
alter role gem_edge set statement_timeout = '8s';
alter role gem_edge set idle_in_transaction_session_timeout = '10s';
alter role gem_edge set lock_timeout = '5s';

set search_path = pg_catalog;

-- ---------- core tables ----------
create table gem.accounts (
  id uuid primary key,
  kind text not null default 'anonymous' check (kind in ('anonymous','linked')),
  status text not null default 'active' check (status in ('active','purchases_suspended','deleted')),
  created_at timestamptz not null default now()
);
create table gem.wallets (
  account_id uuid primary key references gem.accounts(id),
  earned_balance bigint not null default 0 check (earned_balance between 0 and 999999999),
  purchased_balance bigint not null default 0 check (purchased_balance between 0 and 999999999),
  debt bigint not null default 0 check (debt between 0 and 999999999),
  version bigint not null default 0,
  updated_at timestamptz not null default now()
);
create table gem.products (
  product_id text primary key check (product_id ~ '^beamshift_gems_[0-9]+$'),
  gems int not null check (gems > 0),
  active boolean not null default true
);
-- PLACEHOLDER catalog (owner decision pending). Gems per product are the ONLY source of a credited amount.
insert into gem.products values ('beamshift_gems_100',100,true),('beamshift_gems_300',300,true),
  ('beamshift_gems_750',750,true),('beamshift_gems_1600',1600,true);
create table gem.config (key text primary key, int_value int not null);
insert into gem.config values ('cost_hint',20),('cost_reset',30),('reward_first_clear',10),('reward_hourly_cap',60);

create table gem.store_purchases (
  id uuid primary key default gen_random_uuid(),
  account_id uuid not null references gem.accounts(id),
  store text not null check (store in ('google_play','app_store')),
  store_transaction_id text,
  order_id text,
  purchase_token_hash text,
  product_id text not null references gem.products(product_id),
  gems int not null check (gems > 0),
  environment text not null check (environment in ('production','sandbox','test')),
  store_state text not null default 'purchased' check (store_state in ('purchased','refunded')),
  status text not null check (status in ('verified','fulfilled','store_completed')),
  quantity int not null check (quantity = 1),
  binding_ok boolean not null check (binding_ok),
  created_at timestamptz not null default now(),
  fulfilled_at timestamptz,
  store_completed_at timestamptz,
  check ((store='google_play' and purchase_token_hash is not null and length(purchase_token_hash)=64)
      or (store='app_store' and store_transaction_id is not null and length(store_transaction_id)>0)),
  check (status='verified' or fulfilled_at is not null)
);
create unique index uq_purchase_apple_txn on gem.store_purchases(store, store_transaction_id)
  where store_transaction_id is not null and store='app_store';
create unique index uq_purchase_google_token on gem.store_purchases(store, purchase_token_hash)
  where purchase_token_hash is not null;
create index ix_purchases_account on gem.store_purchases(account_id, created_at desc);

create table gem.wallet_ledger (
  id bigserial primary key,
  account_id uuid not null references gem.accounts(id),
  entry_type text not null check (entry_type in ('reward','spend','purchase_credit','refund_debit','admin_adjustment')),
  earned_delta bigint not null default 0,
  purchased_delta bigint not null default 0,
  debt_delta bigint not null default 0,
  earned_after bigint not null check (earned_after >= 0),
  purchased_after bigint not null check (purchased_after >= 0),
  debt_after bigint not null check (debt_after >= 0),
  reason text not null,
  ref_id text,
  purchase_id uuid references gem.store_purchases(id),
  idempotency_key text not null check (length(idempotency_key) > 0),
  created_at timestamptz not null default now(),
  check (entry_type <> 'purchase_credit' or (purchase_id is not null and purchased_delta >= 0)),
  check (entry_type <> 'spend' or (earned_delta <= 0 and purchased_delta <= 0 and earned_delta + purchased_delta < 0))
);
create unique index uq_ledger_idem on gem.wallet_ledger(account_id, idempotency_key);
create unique index uq_one_credit_per_purchase on gem.wallet_ledger(purchase_id) where entry_type='purchase_credit';
create unique index uq_one_debit_per_refund on gem.wallet_ledger(ref_id) where entry_type='refund_debit';
create index ix_ledger_account on gem.wallet_ledger(account_id, id desc);

create function gem.forbid_mutation() returns trigger language plpgsql set search_path = pg_catalog, pg_temp as
$$ begin raise exception 'LEDGER_APPEND_ONLY'; end $$;
create trigger trg_ledger_append_only before update or delete on gem.wallet_ledger
  for each row execute function gem.forbid_mutation();
create trigger trg_ledger_no_truncate before truncate on gem.wallet_ledger
  for each statement execute function gem.forbid_mutation();

create table gem.purchase_verification_attempts (   -- diagnostic, NOT financial: retention-managed
  id bigserial primary key,
  account_id uuid references gem.accounts(id),
  store text not null,
  evidence_key text not null,          -- token hash / transaction id, never a raw token
  result text not null check (result in ('ok','pending','invalid','refunded','retryable_error','permanent_error')),
  error_code text,
  attempts int not null default 1,
  latency_ms int,
  requested_at timestamptz not null default now()
);
create index ix_pva_time on gem.purchase_verification_attempts(requested_at);
create table gem.reward_claims (
  account_id uuid not null references gem.accounts(id),
  reward_key text not null,
  amount int not null check (amount > 0),
  claimed_at timestamptz not null default now(),
  primary key (account_id, reward_key)
);
create table gem.refund_records (
  id uuid primary key default gen_random_uuid(),
  purchase_id uuid not null references gem.store_purchases(id),
  store text not null,
  store_event_id text not null,
  kind text not null check (kind in ('refund','revoke','chargeback')),
  policy text not null check (policy in ('debt','purchased_only','restrict')),
  gems int not null,
  debited int not null check (debited >= 0),
  shortfall int not null check (shortfall >= 0),
  received_at timestamptz not null default now(),
  unique (store, store_event_id),
  unique (purchase_id, kind)
);

-- ---------- identity / recovery state ----------
create table gem.account_links (
  auth_uid uuid primary key,                 -- auth.users.id of a device/session
  account_id uuid not null references gem.accounts(id),
  linked_at timestamptz not null default now(),
  constraint account_links_no_self check (auth_uid <> account_id)
);
create table gem.revoked_auth_users (
  auth_uid uuid primary key,
  revoked_at timestamptz not null default now(),
  reason text not null
);
-- Two purposes with different risk profiles (S4 recovery separation). Plaintext codes are never stored (HMAC-peppered hash).
create table gem.recovery_codes (
  id bigserial primary key,
  account_id uuid not null references gem.accounts(id),
  purpose text not null check (purpose in ('lost_device','add_device')),
  code_hash text not null unique check (code_hash ~ '^[0-9a-f]{64}$'),
  expires_at timestamptz not null,
  allow_keep_sessions boolean not null default false,   -- explicit consent given by the AUTHORISED existing device at issue time
  issued_by_uid uuid,
  created_at timestamptz not null default now(),
  redeemed_at timestamptz,
  revoked_at timestamptz,
  check (purpose = 'add_device' or not allow_keep_sessions)
);
create unique index uq_one_active_recovery on gem.recovery_codes(account_id, purpose)
  where redeemed_at is null and revoked_at is null;
create index ix_recovery_codes_account on gem.recovery_codes(account_id);
-- Audit trail. origin_hmac is HMAC(ORIGIN_PEPPER, ip) computed in the Edge Function: no raw address is ever stored.
create table gem.recovery_attempts (
  id bigserial primary key,
  origin_hmac text,
  subject uuid,                 -- auth uid of the redeeming session
  account_id uuid,              -- target account of a valid-code attempt
  purpose text,
  success boolean not null,
  reason text not null,
  attempted_at timestamptz not null default now()
);
create index ix_recovery_attempts_time on gem.recovery_attempts(attempted_at);
create index ix_recovery_attempts_acct on gem.recovery_attempts(account_id, attempted_at) where success;

-- Generic fixed-window counters (one row per dimension+subject). subject is already an HMAC / uid / account id / '*'.
create table gem.rate_limit_counters (
  dimension text not null,
  subject text not null,
  window_start timestamptz not null,
  window_s int not null check (window_s between 1 and 604800),
  hits int not null check (hits >= 0),
  primary key (dimension, subject)
);
create index ix_rlc_window on gem.rate_limit_counters(window_start);

create table gem.retention_policy (
  table_name text primary key,
  keep interval not null check (keep >= interval '1 day'),
  note text not null
);
insert into gem.retention_policy values
  ('rate_limit_counters',            interval '2 days',   'rows whose window ended more than this ago; legal: none (HMAC-keyed, no raw IP)'),
  ('recovery_attempts',              interval '30 days',  'audit trail incl. origin HMAC: LEGAL REVIEW REQUIRED before production'),
  ('purchase_verification_attempts', interval '30 days',  'diagnostic evidence hashes; the financial record is store_purchases + wallet_ledger (never cleaned)'),
  ('recovery_codes',                 interval '90 days',  'only redeemed / revoked / expired codes, measured from their end of life');

-- ---------- row level security: enabled everywhere, NO policies = deny-all for every non-owner role ----------
alter table gem.accounts enable row level security;
alter table gem.wallets enable row level security;
alter table gem.products enable row level security;
alter table gem.config enable row level security;
alter table gem.store_purchases enable row level security;
alter table gem.wallet_ledger enable row level security;
alter table gem.purchase_verification_attempts enable row level security;
alter table gem.reward_claims enable row level security;
alter table gem.refund_records enable row level security;
alter table gem.account_links enable row level security;
alter table gem.revoked_auth_users enable row level security;
alter table gem.recovery_codes enable row level security;
alter table gem.recovery_attempts enable row level security;
alter table gem.rate_limit_counters enable row level security;
alter table gem.retention_policy enable row level security;
