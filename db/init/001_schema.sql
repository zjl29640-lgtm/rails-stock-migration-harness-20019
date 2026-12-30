CREATE TABLE IF NOT EXISTS depot_parts (
  sku TEXT PRIMARY KEY,
  name TEXT NOT NULL,
  zone TEXT,
  on_hand INTEGER NOT NULL,
  supplier_ref TEXT,
  lots JSONB NOT NULL DEFAULT '[]'::jsonb
);

CREATE TABLE IF NOT EXISTS depot_orders (
  id INTEGER PRIMARY KEY,
  customer_ref TEXT NOT NULL,
  status_code INTEGER NOT NULL,
  status TEXT,
  total_cents INTEGER NOT NULL,
  currency TEXT NOT NULL,
  lines JSONB NOT NULL DEFAULT '[]'::jsonb
);

CREATE TABLE IF NOT EXISTS depot_reservations (
  id INTEGER PRIMARY KEY,
  order_id INTEGER NOT NULL,
  status TEXT NOT NULL,
  allocations JSONB NOT NULL DEFAULT '[]'::jsonb,
  idempotency_key TEXT
);

CREATE TABLE IF NOT EXISTS depot_audit (
  id BIGSERIAL PRIMARY KEY,
  event_type TEXT NOT NULL,
  subject TEXT NOT NULL,
  details JSONB NOT NULL DEFAULT '{}'::jsonb,
  created_at TIMESTAMPTZ NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS depot_orders_status_code_idx
  ON depot_orders (status_code);

CREATE INDEX IF NOT EXISTS depot_reservations_order_idx
  ON depot_reservations (order_id);
