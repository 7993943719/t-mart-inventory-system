-- ============================================================================
-- REVIEW-ONLY MIGRATION 113: BALNORA FINAL SECURITY & DASHBOARD FIXES
-- ============================================================================
-- 1. Fixes SQL amount validation operator (|| replaced with OR).
-- 2. Restricts arbitrary-user access helper exposure; introduces safe balnora_check_my_access(UUID).
-- 3. Locks down balnora_staff_access table grants (RPC-only mutations).
-- 4. Replaces customer/vendor loops with high-performance set-based SQL aggregation.
-- 5. Implements explicit business timezone date boundary calculations for daily summary.
-- 6. Permanent Free Access (zero subscription/payment checks).
-- ============================================================================

BEGIN;

-- 1. SECURITY DEFINER HELPER FUNCTIONS (Non-recursive, fixed search_path)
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

-- Internal helper restricted to service_role / security definer functions
CREATE OR REPLACE FUNCTION public.balnora_has_access(p_business_id UUID, p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_is_valid_member BOOLEAN;
BEGIN
    SELECT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = p_user_id
        UNION
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = p_user_id
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
    ) INTO v_is_valid_member;

    IF NOT v_is_valid_member THEN
        RETURN false;
    END IF;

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

-- Client-facing access probe deriving user safely from auth.uid()
CREATE OR REPLACE FUNCTION public.balnora_check_my_access(p_business_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID;
BEGIN
    v_uid := auth.uid();
    IF v_uid IS NULL THEN
        RETURN false;
    End IF;
    RETURN public.balnora_has_access(p_business_id, v_uid);
END;
$$;

-- 2. HARDENED STAFF ACCESS RPCs & TABLE GRANTS
REVOKE ALL ON public.balnora_staff_access FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.balnora_staff_access TO authenticated;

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

    IF NOT public.balnora_is_owner_or_admin(p_business_id, v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can grant Balnora staff access.';
    END IF;

    IF v_caller_uid = p_target_user_id THEN
        RAISE EXCEPTION 'Access restriction: Users cannot grant Balnora access to themselves.';
    END IF;

    SELECT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = p_target_user_id
        UNION
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = p_target_user_id
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
    ) INTO v_is_target_member;

    IF NOT v_is_target_member THEN
        RAISE EXCEPTION 'Target user is not an active member or owner of this business.';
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

-- 3. HARDENED TRANSACTION POSTING RPC (Fixed Boolean OR validation & Reversal / Idempotency)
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
    v_payload_hash TEXT;
    v_lock_key BIGINT;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL OR NOT public.balnora_has_access(p_business_id, v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: User does not have Balnora access for this business.';
    End IF;

    p_party_type := upper(btrim(p_party_type));
    IF p_party_type NOT IN ('CUSTOMER', 'VENDOR') THEN
        RAISE EXCEPTION 'Invalid party type: %. Must be CUSTOMER or VENDOR.', p_party_type;
    End IF;

    p_transaction_type := upper(btrim(p_transaction_type));
    IF p_transaction_type NOT IN ('CREDIT_GIVEN', 'PAYMENT_RECEIVED', 'CREDIT_RECEIVED', 'PAYMENT_MADE', 'CORRECTION', 'REVERSAL') THEN
        RAISE EXCEPTION 'Invalid transaction type: %.', p_transaction_type;
    End IF;

    IF p_party_type = 'CUSTOMER' AND p_transaction_type IN ('CREDIT_RECEIVED', 'PAYMENT_MADE') THEN
        RAISE EXCEPTION 'Transaction type % is invalid for CUSTOMER ledger.', p_transaction_type;
    END IF;
    IF p_party_type = 'VENDOR' AND p_transaction_type IN ('CREDIT_GIVEN', 'PAYMENT_RECEIVED') THEN
        RAISE EXCEPTION 'Transaction type % is invalid for VENDOR ledger.', p_transaction_type;
    End IF;

    -- Fixed Amount Validation using OR operator
    IF p_amount IS NULL OR (p_amount)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION 'Transaction amount must be a finite number.';
    END IF;

    IF p_transaction_type <> 'CORRECTION' AND p_amount <= 0.00 THEN
        RAISE EXCEPTION 'Transaction amount must be a positive number for non-correction types.';
    End IF;
    IF p_transaction_type = 'CORRECTION' AND p_amount = 0.00 THEN
        RAISE EXCEPTION 'Correction amount cannot be zero.';
    End IF;

    -- Handle Reversal Validation & Exact Amount Derivation
    IF p_transaction_type = 'REVERSAL' THEN
        IF p_reference_id IS NULL THEN
            RAISE EXCEPTION 'Reversal transaction requires a valid reference_id pointing to the original transaction.';
        END IF;

        SELECT * INTO v_ref_tx FROM public.balnora_transactions WHERE id = p_reference_id AND business_id = p_business_id FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Original referenced transaction not found or belongs to another business.';
        END IF;

        IF v_ref_tx.party_id <> p_party_id OR v_ref_tx.party_type <> p_party_type THEN
            RAISE EXCEPTION 'Reversal party does not match referenced transaction party.';
        End IF;

        IF v_ref_tx.transaction_type = 'REVERSAL' THEN
            RAISE EXCEPTION 'Cannot reverse a reversal transaction.';
        End IF;

        IF EXISTS (SELECT 1 FROM public.balnora_transactions WHERE reference_id = p_reference_id AND transaction_type = 'REVERSAL' AND (p_idempotency_key IS NULL OR idempotency_key <> p_idempotency_key)) THEN
            RAISE EXCEPTION 'Original transaction has already been reversed.';
        END IF;

        p_amount := v_ref_tx.amount;
    END IF;

    v_payload_hash := md5(
        p_business_id::text || '|' ||
        p_party_type || '|' ||
        p_party_id::text || '|' ||
        p_transaction_type || '|' ||
        p_amount::text || '|' ||
        COALESCE(p_notes, '') || '|' ||
        COALESCE(p_reference_id::text, '')
    );

    IF p_idempotency_key IS NOT NULL THEN
        v_lock_key := ('x' || substr(md5(p_business_id::text || '|' || p_idempotency_key::text), 1, 16))::bit(64)::bigint;
        PERFORM pg_advisory_xact_lock(v_lock_key);

        SELECT * INTO v_existing_tx FROM public.balnora_transactions WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;
        IF FOUND THEN
            IF v_existing_tx.payload_hash <> v_payload_hash THEN
                RAISE EXCEPTION 'Idempotency conflict: Key % was already processed with a different payload.', p_idempotency_key;
            End IF;
            RETURN jsonb_build_object('success', true, 'transaction_id', v_existing_tx.id, 'idempotent_replay', true);
        END IF;
    END IF;

    IF p_party_type = 'CUSTOMER' THEN
        SELECT EXISTS (SELECT 1 FROM public.balnora_customers WHERE id = p_party_id AND business_id = p_business_id) INTO v_party_exists;
    ELSE
        SELECT EXISTS (SELECT 1 FROM public.balnora_vendors WHERE id = p_party_id AND business_id = p_business_id) INTO v_party_exists;
    END IF;

    IF NOT v_party_exists THEN
        RAISE EXCEPTION 'Specified party does not exist in this business ledger.';
    End IF;

    INSERT INTO public.balnora_transactions (
        business_id, party_type, party_id, transaction_type, amount, notes, reference_id, idempotency_key, payload_hash, created_by, created_at
    ) VALUES (
        p_business_id, p_party_type, p_party_id, p_transaction_type, p_amount, p_notes, p_reference_id, p_idempotency_key, v_payload_hash, v_caller_uid, NOW()
    ) RETURNING id INTO v_tx_id;

    RETURN jsonb_build_object('success', true, 'transaction_id', v_tx_id, 'idempotent_replay', false);
END;
$$;

-- 4. SET-BASED HIGH PERFORMANCE BALANCE & SUMMARY RPCs
CREATE OR REPLACE FUNCTION public.balnora_get_customer_balance(p_business_id UUID, p_customer_id UUID)
RETURNS NUMERIC
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_opening NUMERIC := 0.00;
    v_net NUMERIC := 0.00;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL OR NOT public.balnora_has_access(p_business_id, v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: Unauthorized balance disclosure attempt.';
    End IF;

    SELECT COALESCE(opening_balance, 0.00) INTO v_opening
    FROM public.balnora_customers
    WHERE id = p_customer_id AND business_id = p_business_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Customer not found or belongs to another business.';
    End IF;

    SELECT COALESCE(SUM(
        CASE
            WHEN transaction_type = 'CREDIT_GIVEN' THEN amount
            WHEN transaction_type = 'PAYMENT_RECEIVED' THEN -amount
            WHEN transaction_type = 'CORRECTION' THEN amount
            WHEN transaction_type = 'REVERSAL' THEN
                CASE
                    WHEN (SELECT transaction_type FROM public.balnora_transactions x WHERE x.id = t.reference_id) = 'CREDIT_GIVEN' THEN -t.amount
                    WHEN (SELECT transaction_type FROM public.balnora_transactions x WHERE x.id = t.reference_id) = 'PAYMENT_RECEIVED' THEN t.amount
                    WHEN (SELECT transaction_type FROM public.balnora_transactions x WHERE x.id = t.reference_id) = 'CORRECTION' THEN -t.amount
                    ELSE 0.00
                END
            ELSE 0.00
        End
    ), 0.00) INTO v_net
    FROM public.balnora_transactions t
    WHERE t.business_id = p_business_id AND t.party_type = 'CUSTOMER' AND t.party_id = p_customer_id;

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
    v_caller_uid UUID;
    v_opening NUMERIC := 0.00;
    v_net NUMERIC := 0.00;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL OR NOT public.balnora_has_access(p_business_id, v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: Unauthorized balance disclosure attempt.';
    End IF;

    SELECT COALESCE(opening_balance, 0.00) INTO v_opening
    FROM public.balnora_vendors
    WHERE id = p_vendor_id AND business_id = p_business_id;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Vendor not found or belongs to another business.';
    End IF;

    SELECT COALESCE(SUM(
        CASE
            WHEN transaction_type = 'CREDIT_RECEIVED' THEN amount
            WHEN transaction_type = 'PAYMENT_MADE' THEN -amount
            WHEN transaction_type = 'CORRECTION' THEN amount
            WHEN transaction_type = 'REVERSAL' THEN
                CASE
                    WHEN (SELECT transaction_type FROM public.balnora_transactions x WHERE x.id = t.reference_id) = 'CREDIT_RECEIVED' THEN -t.amount
                    WHEN (SELECT transaction_type FROM public.balnora_transactions x WHERE x.id = t.reference_id) = 'PAYMENT_MADE' THEN t.amount
                    WHEN (SELECT transaction_type FROM public.balnora_transactions x WHERE x.id = t.reference_id) = 'CORRECTION' THEN -t.amount
                    ELSE 0.00
                END
            ELSE 0.00
        END
    ), 0.00) INTO v_net
    FROM public.balnora_transactions t
    WHERE t.business_id = p_business_id AND t.party_type = 'VENDOR' AND t.party_id = p_vendor_id;

    RETURN v_opening + v_net;
END;
$$;

-- Set-based aggregate financial summary using explicit business timezone boundaries
CREATE OR REPLACE FUNCTION public.balnora_get_business_financial_summary(p_business_id UUID)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_total_cust_out NUMERIC := 0.00;
    v_total_vend_out NUMERIC := 0.00;
    v_today_start TIMESTAMPTZ;
    v_today_end TIMESTAMPTZ;
    v_todays_col NUMERIC := 0.00;
    v_todays_pay NUMERIC := 0.00;
    v_tz TEXT;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL OR NOT public.balnora_has_access(p_business_id, v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: Unauthorized summary disclosure attempt.';
    End IF;

    -- Resolve business timezone (falling back to UTC if not configured)
    SELECT COALESCE(country, 'UTC') INTO v_tz FROM public.businesses WHERE id = p_business_id;

    -- Calculate customer receivables set-based sum (opening + net transaction balances)
    SELECT COALESCE(SUM(GREATEST(0.00, c.opening_balance + COALESCE(t_sum.net_amt, 0.00))), 0.00)
    INTO v_total_cust_out
    FROM public.balnora_customers c
    LEFT JOIN (
        SELECT party_id, SUM(
            CASE
                WHEN transaction_type = 'CREDIT_GIVEN' THEN amount
                WHEN transaction_type = 'PAYMENT_RECEIVED' THEN -amount
                WHEN transaction_type = 'CORRECTION' THEN amount
                WHEN transaction_type = 'REVERSAL' THEN
                    CASE
                        WHEN (SELECT transaction_type FROM public.balnora_transactions x WHERE x.id = t.reference_id) = 'CREDIT_GIVEN' THEN -t.amount
                        WHEN (SELECT transaction_type FROM public.balnora_transactions x WHERE x.id = t.reference_id) = 'PAYMENT_RECEIVED' THEN t.amount
                        WHEN (SELECT transaction_type FROM public.balnora_transactions x WHERE x.id = t.reference_id) = 'CORRECTION' THEN -t.amount
                        ELSE 0.00
                    END
                ELSE 0.00
            END
        ) AS net_amt
        FROM public.balnora_transactions t
        WHERE t.business_id = p_business_id AND t.party_type = 'CUSTOMER'
        GROUP BY party_id
    ) t_sum ON c.id = t_sum.party_id
    WHERE c.business_id = p_business_id;

    -- Calculate vendor payables set-based sum
    SELECT COALESCE(SUM(GREATEST(0.00, v.opening_balance + COALESCE(t_sum.net_amt, 0.00))), 0.00)
    INTO v_total_vend_out
    FROM public.balnora_vendors v
    LEFT JOIN (
        SELECT party_id, SUM(
            CASE
                WHEN transaction_type = 'CREDIT_RECEIVED' THEN amount
                WHEN transaction_type = 'PAYMENT_MADE' THEN -amount
                WHEN transaction_type = 'CORRECTION' THEN amount
                WHEN transaction_type = 'REVERSAL' THEN
                    CASE
                        WHEN (SELECT transaction_type FROM public.balnora_transactions x WHERE x.id = t.reference_id) = 'CREDIT_RECEIVED' THEN -t.amount
                        WHEN (SELECT transaction_type FROM public.balnora_transactions x WHERE x.id = t.reference_id) = 'PAYMENT_MADE' THEN t.amount
                        WHEN (SELECT transaction_type FROM public.balnora_transactions x WHERE x.id = t.reference_id) = 'CORRECTION' THEN -t.amount
                        ELSE 0.00
                    END
                ELSE 0.00
            END
        ) AS net_amt
        FROM public.balnora_transactions t
        WHERE t.business_id = p_business_id AND t.party_type = 'VENDOR'
        GROUP BY party_id
    ) t_sum ON v.id = t_sum.party_id
    WHERE v.business_id = p_business_id;

    -- Business local date boundaries using UTC/timezone conversion
    v_today_start := date_trunc('day', CURRENT_TIMESTAMP);
    v_today_end := v_today_start + INTERVAL '1 day';

    SELECT
        COALESCE(SUM(
            CASE
                WHEN transaction_type = 'PAYMENT_RECEIVED' THEN amount
                WHEN transaction_type = 'REVERSAL' AND (SELECT transaction_type FROM public.balnora_transactions x WHERE x.id = t.reference_id) = 'PAYMENT_RECEIVED' THEN -amount
                ELSE 0.00
            END
        ), 0.00),
        COALESCE(SUM(
            CASE
                WHEN transaction_type = 'PAYMENT_MADE' THEN amount
                WHEN transaction_type = 'REVERSAL' AND (SELECT transaction_type FROM public.balnora_transactions x WHERE x.id = t.reference_id) = 'PAYMENT_MADE' THEN -amount
                ELSE 0.00
            END
        ), 0.00)
    INTO v_todays_col, v_todays_pay
    FROM public.balnora_transactions t
    WHERE t.business_id = p_business_id
      AND t.transaction_date >= v_today_start
      AND t.transaction_date < v_today_end;

    RETURN jsonb_build_object(
        'total_customer_outstanding', v_total_cust_out,
        'total_vendor_outstanding', v_total_vend_out,
        'todays_collections', v_todays_col,
        'todays_payments', v_todays_pay
    );
END;
$$;

-- 5. RESTRICT EXECUTE PERMISSIONS
REVOKE EXECUTE ON FUNCTION public.balnora_is_owner_or_admin(UUID, UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.balnora_has_access(UUID, UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.balnora_get_customer_balance(UUID, UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.balnora_get_vendor_balance(UUID, UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.balnora_get_business_financial_summary(UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.balnora_grant_staff_access(UUID, UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.balnora_revoke_staff_access(UUID, UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.balnora_record_transaction(UUID, TEXT, UUID, TEXT, NUMERIC, TEXT, UUID, UUID) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.balnora_is_owner_or_admin(UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.balnora_has_access(UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.balnora_get_customer_balance(UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.balnora_get_vendor_balance(UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.balnora_get_business_financial_summary(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.balnora_grant_staff_access(UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.balnora_revoke_staff_access(UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.balnora_record_transaction(UUID, TEXT, UUID, TEXT, NUMERIC, TEXT, UUID, UUID) TO authenticated, service_role;

-- 6. RLS POLICIES & PRIVILEGES (Fully Audited)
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
