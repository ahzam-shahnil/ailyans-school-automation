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
CREATE POLICY sub_read ON public.subscriptions
  FOR SELECT
  USING (true);

-- No INSERT, UPDATE, or DELETE policies for anon or authenticated roles.
-- Writes are strictly restricted to service_role (operator / Supabase dashboard).
