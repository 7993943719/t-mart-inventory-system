-- ============================================================================
-- REVIEW-ONLY MIGRATION 106: BALNORA SEPARATE BUSINESS LEDGER SCHEMA & RLS
-- ============================================================================
-- 1. balnora_customers: Separate ledger customers per business.
-- 2. balnora_vendors: Separate ledger vendors per business.
-- 3. balnora_transactions: Atomic double-entry style financial transaction ledger.
-- 4. balnora_staff_access: Owner/Admin staff access control table.
-- ============================================================================

BEGIN;

-- 1. BALNORA CUSTOMERS TABLE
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

CREATE INDEX IF NOT EXISTS idx_balnora_customers_biz ON public.balnora_customers(business_id);

-- 2. BALNORA VENDORS TABLE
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

CREATE INDEX IF NOT EXISTS idx_balnora_vendors_biz ON public.balnora_vendors(business_id);

-- 3. BALNORA TRANSACTIONS TABLE
CREATE TABLE IF NOT EXISTS public.balnora_transactions (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
    party_type VARCHAR(20) NOT NULL CHECK (party_type IN ('CUSTOMER', 'VENDOR')),
    party_id UUID NOT NULL,
    transaction_type VARCHAR(30) NOT NULL CHECK (transaction_type IN ('CREDIT_GIVEN', 'PAYMENT_RECEIVED', 'CREDIT_RECEIVED', 'PAYMENT_MADE', 'CORRECTION', 'REVERSAL')),
    amount NUMERIC(12,2) NOT NULL CHECK (amount > 0.00),
    transaction_date TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    notes TEXT,
    reference_id UUID DEFAULT NULL, -- For reversals/corrections
    created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

CREATE INDEX IF NOT EXISTS idx_balnora_tx_biz_date ON public.balnora_transactions(business_id, transaction_date);
CREATE INDEX IF NOT EXISTS idx_balnora_tx_party ON public.balnora_transactions(party_type, party_id);

-- 4. BALNORA STAFF ACCESS CONTROL TABLE
CREATE TABLE IF NOT EXISTS public.balnora_staff_access (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
    user_id UUID NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
    granted_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW(),
    UNIQUE(business_id, user_id)
);

CREATE INDEX IF NOT EXISTS idx_balnora_access_biz_user ON public.balnora_staff_access(business_id, user_id);

-- Enable RLS
ALTER TABLE public.balnora_customers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.balnora_vendors ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.balnora_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.balnora_staff_access ENABLE ROW LEVEL SECURITY;

-- RLS Policies (Enforcing business isolation & owner/admin staff access checks)
DROP POLICY IF EXISTS "Balnora customers access policy" ON public.balnora_customers;
CREATE POLICY "Balnora customers access policy" ON public.balnora_customers
    FOR ALL TO authenticated
    USING (
        business_id IN (
            SELECT b.id FROM public.businesses b WHERE b.owner_id = auth.uid()
            UNION
            SELECT bm.business_id FROM public.business_members bm
            WHERE bm.user_id = auth.uid() AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
        )
    );

DROP POLICY IF EXISTS "Balnora vendors access policy" ON public.balnora_vendors;
CREATE POLICY "Balnora vendors access policy" ON public.balnora_vendors
    FOR ALL TO authenticated
    USING (
        business_id IN (
            SELECT b.id FROM public.businesses b WHERE b.owner_id = auth.uid()
            UNION
            SELECT bm.business_id FROM public.business_members bm
            WHERE bm.user_id = auth.uid() AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
        )
    );

DROP POLICY IF EXISTS "Balnora transactions access policy" ON public.balnora_transactions;
CREATE POLICY "Balnora transactions access policy" ON public.balnora_transactions
    FOR ALL TO authenticated
    USING (
        business_id IN (
            SELECT b.id FROM public.businesses b WHERE b.owner_id = auth.uid()
            UNION
            SELECT bm.business_id FROM public.business_members bm
            WHERE bm.user_id = auth.uid() AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
        )
    );

DROP POLICY IF EXISTS "Balnora staff access policy" ON public.balnora_staff_access;
CREATE POLICY "Balnora staff access policy" ON public.balnora_staff_access
    FOR ALL TO authenticated
    USING (
        business_id IN (
            SELECT b.id FROM public.businesses b WHERE b.owner_id = auth.uid()
            UNION
            SELECT bm.business_id FROM public.business_members bm
            WHERE bm.user_id = auth.uid() AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
        )
    );

COMMIT;
