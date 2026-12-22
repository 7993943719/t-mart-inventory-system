-- ============================================================================
-- BALNORA STAGING RUNNER FOR tweb_balnora_staging (MIGRATION 114)
-- ============================================================================
-- 1. Sets up auth schema & mocks.
-- 2. Creates core tenant tables.
-- 3. Includes migration 106.
-- 4. Includes migration 114.
-- 5. Includes 18-scenario runtime test suite.
-- Wrapped in an atomic transaction ending with ROLLBACK;.
-- ============================================================================

BEGIN;

-- 1. AUTH SCHEMA & MOCKS
CREATE SCHEMA IF NOT EXISTS auth;
CREATE TABLE IF NOT EXISTS auth.users (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    email TEXT
);

CREATE OR REPLACE FUNCTION auth.uid()
RETURNS UUID
LANGUAGE sql
STABLE
AS $$
  SELECT NULLIF(current_setting('request.jwt.claim.sub', true), '')::UUID;
$$;

CREATE OR REPLACE FUNCTION auth.role()
RETURNS TEXT
LANGUAGE sql
STABLE
AS $$
  SELECT COALESCE(nullif(current_setting('request.jwt.claim.role', true), ''), 'authenticated');
$$;

-- 2. CORE TENANT TABLES (Businesses, Members, Subscriptions, Products)
CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

CREATE TABLE IF NOT EXISTS public.businesses (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    name VARCHAR(255) NOT NULL,
    business_type VARCHAR(100) NOT NULL DEFAULT 'Supermarket',
    phone VARCHAR(50),
    address TEXT,
    city VARCHAR(100),
    state VARCHAR(100),
    country VARCHAR(100) DEFAULT 'India',
    owner_id UUID REFERENCES auth.users(id) ON DELETE CASCADE,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.business_members (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    business_id UUID REFERENCES public.businesses(id) ON DELETE CASCADE,
    user_id UUID REFERENCES auth.users(id) ON DELETE CASCADE,
    role VARCHAR(50) NOT NULL DEFAULT 'OWNER' CHECK (role IN ('OWNER', 'ADMIN', 'MANAGER', 'STAFF', 'SECOND_ADMIN')),
    status VARCHAR(20) DEFAULT 'active',
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    UNIQUE(business_id, user_id)
);

CREATE TABLE IF NOT EXISTS public.subscriptions (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    business_id UUID REFERENCES public.businesses(id) ON DELETE CASCADE,
    status VARCHAR(50) DEFAULT 'active',
    current_period_end TIMESTAMP WITH TIME ZONE,
    enabled_features JSONB DEFAULT '["pos", "billing"]'::jsonb,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.products (
    id UUID PRIMARY KEY DEFAULT uuid_generate_v4(),
    business_id UUID REFERENCES public.businesses(id) ON DELETE CASCADE,
    name VARCHAR(255) NOT NULL,
    barcode VARCHAR(100),
    selling_price NUMERIC(10,2) NOT NULL DEFAULT 0.00,
    purchase_price NUMERIC(10,2) NOT NULL DEFAULT 0.00,
    stock_quantity NUMERIC(10,2) NOT NULL DEFAULT 0.00,
    track_expiry BOOLEAN DEFAULT false,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- 3. INCLUDE MIGRATION 106 & MIGRATION 114
\i 'C:/Users/Pavan kumar/Downloads/tmart-supabase-auth/supabase/migrations/review-only/106_balnora_separate_business_ledger.sql'
\i 'C:/Users/Pavan kumar/Downloads/tmart-supabase-auth/supabase/migrations/review-only/114_balnora_final_security_and_timezone.sql'

-- 4. INCLUDE 18-SCENARIO RUNTIME TEST SUITE
\i 'C:/Users/Pavan kumar/Downloads/tmart-supabase-auth/supabase/migrations/review-only/114_balnora_runtime_test_suite.sql'

ROLLBACK;
