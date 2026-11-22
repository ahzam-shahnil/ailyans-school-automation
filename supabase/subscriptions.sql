-- ==============================================================================
-- ByteWave SaaS — Subscriptions Table & RLS Policies (Phase J-5)
-- Run once by operator in Supabase SQL Editor.
-- ==============================================================================

CREATE TABLE IF NOT EXISTS public.subscriptions (
  school_id TEXT PRIMARY KEY,
  plan TEXT NOT NULL DEFAULT 'standard',
  status TEXT NOT NULL DEFAULT 'active',
  expires_at TIMESTAMPTZ NOT NULL,
  notes TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

-- Enable Row Level Security (RLS)
ALTER TABLE public.subscriptions ENABLE ROW LEVEL SECURITY;

-- Read policy: Permissive SELECT for public anon key clients.
-- Non-sensitive metadata (plan, status, expiry) so clean tenants can check
-- their own subscription without requiring individual Supabase Auth accounts.
DROP POLICY IF EXISTS sub_read ON public.subscriptions;
CREATE POLICY sub_read ON public.subscriptions
  FOR SELECT
  USING (true);

-- No INSERT, UPDATE, or DELETE policies for anon or authenticated roles.
-- Writes are strictly restricted to service_role (operator / Supabase dashboard).

-- ==============================================================================
-- ByteWave SaaS — Dynamic Billing / Payment Config (Phase J-5b)
-- Single-row configuration table managed live from Supabase dashboard.
-- ==============================================================================

CREATE TABLE IF NOT EXISTS public.billing_config (
  id TEXT PRIMARY KEY DEFAULT 'default' CHECK (id = 'default'),
  raast_id TEXT,
  bank_name TEXT,
  account_title TEXT,
  account_number TEXT,
  iban TEXT,
  easypaisa TEXT,
  jazzcash TEXT,
  whatsapp TEXT NOT NULL,
  instructions TEXT,
  updated_at TIMESTAMPTZ NOT NULL DEFAULT NOW()
);

ALTER TABLE public.billing_config ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS billing_config_read ON public.billing_config;
CREATE POLICY billing_config_read ON public.billing_config FOR SELECT USING (true);
-- Writes restricted to service_role / Supabase dashboard only.

INSERT INTO public.billing_config (
  id, whatsapp, raast_id, bank_name, account_title, account_number, iban, easypaisa, jazzcash, instructions
)
VALUES (
  'default', '+923350877890', '03350877890', 'SadaPay', 'Ahzam Shahnil', '03350877890', 'PK36SADA00000000101000000001', '03166702136', '03166702136',
  'Pay via any rail below and WhatsApp the receipt.'
)
ON CONFLICT (id) DO NOTHING;
