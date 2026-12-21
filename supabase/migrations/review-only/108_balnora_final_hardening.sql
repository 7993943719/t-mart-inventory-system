-- ============================================================================
-- REVIEW-ONLY MIGRATION 108: BALNORA FINAL SECURITY, FINANCIAL & IDEMPOTENCY HARDENING
-- ============================================================================
-- 1. Idempotency support on balnora_transactions (business_id, idempotency_key).
-- 2. Hardened SECURITY DEFINER helper functions and RLS policies (preventing self-grants, cross-business leaks).
-- 3. Complete server-side SQL aggregation functions for customer and vendor outstanding balances (no limit 200).
-- 4. Reversal and correction validation with reference integrity.
-- ============================================================================

BEGIN;

-- 1. ADD IDEMPOTENCY KEY TO TRANSACTIONS & AUDIT COLUMNS
ALTER TABLE public.balnora_transactions
ADD COLUMN IF NOT EXISTS idempotency_key UUID DEFAULT NULL;

-- Business-scoped unique constraint for idempotent submissions
CREATE UNIQUE INDEX IF NOT EXISTS idx_balnora_tx_biz_idempotency
ON public.balnora_transactions(business_id, idempotency_key)
WHERE idempotency_key IS NOT NULL;

-- 2. SECURITY DEFINER HELPER FUNCTIONS (Non-recursive, fixed search_path)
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
DECLARE
    v_is_active_member BOOLEAN;
BEGIN
    -- Verify user is an active member of this business
    SELECT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = p_user_id
        UNION
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = p_user_id
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
    ) INTO v_is_active_member;

    IF NOT v_is_active_member THEN
        RETURN false;
    END IF;

    -- Owner/Admin always have access
    IF public.balnora_is_owner_or_admin(p_business_id, p_user_id) THEN
        RETURN true;
    END IF;

    -- Staff require explicit active grant in balnora_staff_access
    RETURN EXISTS (
        SELECT 1 FROM public.balnora_staff_access bsa
        WHERE bsa.business_id = p_business_id
          AND bsa.user_id = p_user_id
    );
END;
$$;

-- 3. HARDENED STAFF GRANT & REVOKE RPCs
CREATE OR REPLACE FUNCTION public.balnora_grant_staff_access(p_business_id UUID, p_target_user_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_is_target_member BOOLEAN;
BEGIN
    v_caller_uid := auth.uid();

    -- Only Owner/Admin can grant access
    IF NOT public.balnora_is_owner_or_admin(p_business_id, v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can grant Balnora staff access.';
    END IF;

    -- Staff cannot grant access to themselves or others
    IF v_caller_uid = p_target_user_id THEN
        RAISE EXCEPTION 'Access restriction: Users cannot grant Balnora access to themselves.';
    END IF;

    -- Verify target user is an active member of the business
    SELECT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = p_target_user_id
        UNION
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = p_target_user_id
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
    ) INTO v_is_target_member;

    IF NOT v_is_target_member THEN
        RAISE EXCEPTION 'Target user is not an active member of this business.';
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

-- 4. HARDENED TRANSACTION POSTING RPC (With Idempotency & Reversal Validation)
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
    v_existing_tx record;
    v_ref_tx record;
BEGIN
    v_caller_uid := auth.uid();
    IF NOT public.balnora_has_access(p_business_id, v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: User does not have Balnora access for this business.';
    END IF;

    -- Idempotency check
    IF p_idempotency_key IS NOT NULL THEN
        SELECT * INTO v_existing_tx FROM public.balnora_transactions WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;
        IF FOUND THEN
            RETURN jsonb_build_object('success', true, 'transaction_id', v_existing_tx.id, 'idempotent_replay', true);
        End IF;
    END IF;

    IF p_amount IS NULL OR p_amount <= 0.00 OR (p_amount)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION 'Transaction amount must be a positive finite number.';
    END IF;

    p_party_type := upper(btrim(p_party_type));
    IF p_party_type NOT IN ('CUSTOMER', 'VENDOR') THEN
        RAISE EXCEPTION 'Invalid party type: %. Must be CUSTOMER or VENDOR.', p_party_type;
    END IF;

    p_transaction_type := upper(btrim(p_transaction_type));
    IF p_transaction_type NOT IN ('CREDIT_GIVEN', 'PAYMENT_RECEIVED', 'CREDIT_RECEIVED', 'PAYMENT_MADE', 'CORRECTION', 'REVERSAL') THEN
        RAISE EXCEPTION 'Invalid transaction type: %.', p_transaction_type;
    END IF;

    -- Verify party belongs to same business and correct table
    IF p_party_type = 'CUSTOMER' THEN
        SELECT EXISTS (SELECT 1 FROM public.balnora_customers WHERE id = p_party_id AND business_id = p_business_id) INTO v_party_exists;
    ELSE
        SELECT EXISTS (SELECT 1 FROM public.balnora_vendors WHERE id = p_party_id AND business_id = p_business_id) INTO v_party_exists;
    END IF;

    IF NOT v_party_exists THEN
        RAISE EXCEPTION 'Specified party does not exist in this business ledger.';
    End IF;

    -- Verify reference for reversals
    IF p_transaction_type = 'REVERSAL' THEN
        IF p_reference_id IS NULL THEN
            RAISE EXCEPTION 'Reversal transaction requires a valid reference_id pointing to the original transaction.';
        END IF;

        SELECT * INTO v_ref_tx FROM public.balnora_transactions WHERE id = p_reference_id AND business_id = p_business_id;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Original referenced transaction not found or belongs to another business.';
        End IF;

        IF v_ref_tx.party_id <> p_party_id OR v_ref_tx.party_type <> p_party_type THEN
            RAISE EXCEPTION 'Reversal party does not match referenced transaction party.';
        END IF;

        -- Prevent duplicate reversals
        IF EXISTS (SELECT 1 FROM public.balnora_transactions WHERE reference_id = p_reference_id AND transaction_type = 'REVERSAL') THEN
            RAISE EXCEPTION 'Original transaction has already been reversed.';
        End IF;
    END IF;

    INSERT INTO public.balnora_transactions (
        business_id, party_type, party_id, transaction_type, amount, notes, reference_id, idempotency_key, created_by, created_at
    ) VALUES (
        p_business_id, p_party_type, p_party_id, p_transaction_type, p_amount, p_notes, p_reference_id, p_idempotency_key, v_caller_uid, NOW()
    ) RETURNING id INTO v_tx_id;

    RETURN jsonb_build_object('success', true, 'transaction_id', v_tx_id, 'idempotent_replay', false);
END;
$$;

-- 5. COMPLETE BALANCE AGGREGATION FUNCTIONS (No limit 200)
CREATE OR REPLACE FUNCTION public.balnora_get_customer_balance(p_business_id UUID, p_customer_id UUID)
RETURNS NUMERIC
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_opening NUMERIC := 0.00;
    v_net NUMERIC := 0.00;
BEGIN
    SELECT COALESCE(opening_balance, 0.00) INTO v_opening FROM public.balnora_customers WHERE id = p_customer_id AND business_id = p_business_id;
    IF NOT FOUND THEN RETURN 0.00; END IF;

    SELECT COALESCE(SUM(
        CASE
            WHEN transaction_type IN ('CREDIT_GIVEN', 'CORRECTION') THEN amount
            WHEN transaction_type IN ('PAYMENT_RECEIVED', 'REVERSAL') THEN -amount
            ELSE 0.00
        END
    ), 0.00) INTO v_net
    FROM public.balnora_transactions
    WHERE business_id = p_business_id AND party_type = 'CUSTOMER' AND party_id = p_customer_id;

    RETURN v_opening + v_net;
END;
$$;

CREATE OR REPLACE FUNCTION public.balnora_get_vendor_balance(p_business_id UUID, p_vendor_id UUID)
RETURNS NUMERIC
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_opening NUMERIC := 0.00;
    v_net NUMERIC := 0.00;
BEGIN
    SELECT COALESCE(opening_balance, 0.00) INTO v_opening FROM public.balnora_vendors WHERE id = p_vendor_id AND business_id = p_business_id;
    IF NOT FOUND THEN RETURN 0.00; END IF;

    SELECT COALESCE(SUM(
        CASE
            WHEN transaction_type IN ('CREDIT_RECEIVED', 'CORRECTION') THEN amount
            WHEN transaction_type IN ('PAYMENT_MADE', 'REVERSAL') THEN -amount
            ELSE 0.00
        END
    ), 0.00) INTO v_net
    FROM public.balnora_transactions
    WHERE business_id = p_business_id AND party_type = 'VENDOR' AND party_id = p_vendor_id;

    RETURN v_opening + v_net;
END;
$$;

-- 6. HARDENED RLS POLICIES (Replacing permissive policies)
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
    WITH CHECK (public.balnora_has_access(business_id, auth.uid()));

DROP POLICY IF EXISTS "Balnora staff access policy" ON public.balnora_staff_access;
CREATE POLICY "Balnora staff access policy" ON public.balnora_staff_access
    FOR ALL TO authenticated
    USING (public.balnora_is_owner_or_admin(business_id, auth.uid()))
    WITH CHECK (public.balnora_is_owner_or_admin(business_id, auth.uid()));

-- Revoke direct mutations on transactions
REVOKE INSERT, UPDATE, DELETE ON public.balnora_transactions FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.balnora_transactions TO authenticated;

COMMIT;
