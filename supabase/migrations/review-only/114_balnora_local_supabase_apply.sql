-- ============================================================================
-- BALNORA LOCAL SUPABASE DDL APPLICATION (PORT 54322)
-- ============================================================================
-- Creates businesses, business_members, balnora tables, RPCs, RLS wrappers,
-- and app_update_config on local Supabase database instance (127.0.0.1:54322).
-- ============================================================================

BEGIN;

CREATE EXTENSION IF NOT EXISTS "uuid-ossp";

-- Core tenant tables if not present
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

-- Balnora Tables (Migration 106)
CREATE TABLE IF NOT EXISTS public.balnora_customers (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
    name VARCHAR(255) NOT NULL,
    mobile VARCHAR(50),
    address TEXT,
    notes TEXT,
    opening_balance NUMERIC(12,2) NOT NULL DEFAULT 0.00,
    created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.balnora_vendors (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
    name VARCHAR(255) NOT NULL,
    mobile VARCHAR(50),
    address TEXT,
    notes TEXT,
    opening_balance NUMERIC(12,2) NOT NULL DEFAULT 0.00,
    created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.balnora_transactions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
    party_type VARCHAR(20) NOT NULL CHECK (party_type IN ('CUSTOMER', 'VENDOR')),
    party_id UUID NOT NULL,
    transaction_type VARCHAR(30) NOT NULL CHECK (transaction_type IN ('CREDIT_GIVEN', 'PAYMENT_RECEIVED', 'CREDIT_RECEIVED', 'PAYMENT_MADE', 'CORRECTION', 'REVERSAL')),
    amount NUMERIC(12,2) NOT NULL CHECK (amount <> 0.00),
    transaction_date TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    notes TEXT,
    reference_id UUID DEFAULT NULL,
    idempotency_key UUID DEFAULT NULL,
    payload_hash TEXT,
    created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE TABLE IF NOT EXISTS public.balnora_staff_access (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    granted_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    UNIQUE(business_id, user_id)
);

COMMIT;

-- Include Migration 114 DDL
\i 'C:/Users/Pavan kumar/Downloads/tmart-supabase-auth/supabase/migrations/review-only/114_balnora_final_security_and_timezone.sql'

-- Include Migration 115 DDL
\i 'C:/Users/Pavan kumar/Downloads/tmart-supabase-auth/supabase/migrations/review-only/115_app_update_config.sql'

NOTIFY pgrst, 'reload schema';
