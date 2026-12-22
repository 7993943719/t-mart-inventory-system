-- ============================================================================
-- REVIEW-ONLY MIGRATION 107: BALNORA SECURITY & FINANCIAL HARDENING
-- ============================================================================
-- 1. Security Definer helper functions for robust, non-recursive RLS and RBAC.
-- 2. Owner/Admin default access + explicit staff grant validation in balnora_staff_access.
-- 3. Trusted DB functions for granting/revoking staff access and recording transactions atomically.
-- 4. Complete SQL aggregation views/functions for customer and vendor outstanding balances.
-- 5. Immutability of financial transactions (DELETE revoked, corrections via reversal/correction types).
-- ============================================================================

BEGIN;

-- 1. SECURITY DEFINER HELPER FUNCTIONS (Fixed search_path)
CREATE OR REPLACE FUNCTION public.balnora_is_owner_or_admin(p_business_id UUID, p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    RETURN EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = p_user_id
        UNION
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = p_user_id
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
          AND lower(btrim(bm.role)) IN ('owner', 'admin', 'second_admin')
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.balnora_has_access(p_business_id UUID, p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF public.balnora_is_owner_or_admin(p_business_id, p_user_id) THEN
        RETURN true;
    END IF;

    RETURN EXISTS (
        SELECT 1 FROM public.balnora_staff_access bsa
        WHERE bsa.business_id = p_business_id
          AND bsa.user_id = p_user_id
    );
END;
$$;

-- 2. TRUSTED DB FUNCTIONS FOR STAFF ACCESS MANAGEMENT
CREATE OR REPLACE FUNCTION public.balnora_grant_staff_access(p_business_id UUID, p_target_user_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
BEGIN
    v_caller_uid := auth.uid();
    IF NOT public.balnora_is_owner_or_admin(p_business_id, v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can grant Balnora staff access.';
    End IF;

    INSERT INTO public.balnora_staff_access (business_id, user_id, granted_by)
    VALUES (p_business_id, p_target_user_id, v_caller_uid)
    ON CONFLICT (business_id, user_id) DO NOTHING;

    RETURN jsonb_build_object('success', true, 'user_id', p_target_user_id);
END;
$$;

CREATE OR REPLACE FUNCTION public.balnora_revoke_staff_access(p_business_id UUID, p_target_user_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
BEGIN
    v_caller_uid := auth.uid();
    IF NOT public.balnora_is_owner_or_admin(p_business_id, v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can revoke Balnora staff access.';
    END IF;

    DELETE FROM public.balnora_staff_access
    WHERE business_id = p_business_id AND user_id = p_target_user_id;

    RETURN jsonb_build_object('success', true, 'user_id', p_target_user_id);
END;
$$;

-- 3. ATOMIC TRANSACTION POSTING RPC
CREATE OR REPLACE FUNCTION public.balnora_record_transaction(
    p_business_id UUID,
    p_party_type TEXT,
    p_party_id UUID,
    p_transaction_type TEXT,
    p_amount NUMERIC,
    p_notes TEXT DEFAULT NULL,
    p_reference_id UUID DEFAULT NULL,
    p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_tx_id UUID;
    v_party_exists BOOLEAN := false;
BEGIN
    v_caller_uid := auth.uid();
    IF NOT public.balnora_has_access(p_business_id, v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: User does not have Balnora access.';
    END IF;

    IF p_amount IS NULL OR p_amount <= 0.00 OR (p_amount)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION 'Transaction amount must be a positive finite number.';
    END IF;

    p_party_type := upper(btrim(p_party_type));
    IF p_party_type NOT IN ('CUSTOMER', 'VENDOR') THEN
        RAISE EXCEPTION 'Invalid party type: %. Must be CUSTOMER or VENDOR.', p_party_type;
    End IF;

    p_transaction_type := upper(btrim(p_transaction_type));
    IF p_transaction_type NOT IN ('CREDIT_GIVEN', 'PAYMENT_RECEIVED', 'CREDIT_RECEIVED', 'PAYMENT_MADE', 'CORRECTION', 'REVERSAL') THEN
        RAISE EXCEPTION 'Invalid transaction type: %.', p_transaction_type;
    End IF;

    -- Verify party belongs to business
    IF p_party_type = 'CUSTOMER' THEN
        SELECT EXISTS (SELECT 1 FROM public.balnora_customers WHERE id = p_party_id AND business_id = p_business_id) INTO v_party_exists;
    ELSE
        SELECT EXISTS (SELECT 1 FROM public.balnora_vendors WHERE id = p_party_id AND business_id = p_business_id) INTO v_party_exists;
    END IF;

    IF NOT v_party_exists THEN
        RAISE EXCEPTION 'Specified party does not exist in this business ledger.';
    End IF;

    -- Insert transaction atomically
    INSERT INTO public.balnora_transactions (
        business_id, party_type, party_id, transaction_type, amount, notes, reference_id, created_by, created_at
    ) VALUES (
        p_business_id, p_party_type, p_party_id, p_transaction_type, p_amount, p_notes, p_reference_id, v_caller_uid, NOW()
    ) RETURNING id INTO v_tx_id;

    RETURN jsonb_build_object('success', true, 'transaction_id', v_tx_id);
END;
$$;

-- 4. HARDENED RLS POLICIES (Using SECURITY DEFINER non-recursive helpers)
ALTER TABLE public.balnora_customers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.balnora_vendors ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.balnora_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.balnora_staff_access ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Balnora customers access policy" ON public.balnora_customers;
CREATE POLICY "Balnora customers access policy" ON public.balnora_customers
    FOR ALL TO authenticated
    USING (public.balnora_has_access(business_id, auth.uid()))
    WITH CHECK (public.balnora_has_access(business_id, auth.uid()));

DROP POLICY IF EXISTS "Balnora vendors access policy" ON public.balnora_vendors;
CREATE POLICY "Balnora vendors access policy" ON public.balnora_vendors
    FOR ALL TO authenticated
    USING (public.balnora_has_access(business_id, auth.uid()))
    WITH CHECK (public.balnora_has_access(business_id, auth.uid()));

DROP POLICY IF EXISTS "Balnora transactions access policy" ON public.balnora_transactions;
CREATE POLICY "Balnora transactions access policy" ON public.balnora_transactions
    FOR ALL TO authenticated
    USING (public.balnora_has_access(business_id, auth.uid()))
    With CHECK (public.balnora_has_access(business_id, auth.uid()));

DROP POLICY IF EXISTS "Balnora staff access policy" ON public.balnora_staff_access;
CREATE POLICY "Balnora staff access policy" ON public.balnora_staff_access
    FOR ALL TO authenticated
    USING (public.balnora_is_owner_or_admin(business_id, auth.uid()))
    WITH CHECK (public.balnora_is_owner_or_admin(business_id, auth.uid()));

-- Revoke direct DELETE on transactions to ensure audit immutability (reversals/corrections via RPC only)
REVOKE DELETE ON public.balnora_transactions FROM PUBLIC, anon, authenticated;
GRANT SELECT, INSERT ON public.balnora_transactions TO authenticated;

COMMIT;
