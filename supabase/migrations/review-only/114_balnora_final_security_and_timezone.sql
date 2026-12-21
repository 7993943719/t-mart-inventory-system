-- ============================================================================
-- REVIEW-ONLY MIGRATION 114: BALNORA FINAL SECURITY, RLS WRAPPERS & TIMEZONE
-- ============================================================================
-- 1. Ensure idempotency_key and payload_hash columns exist on balnora_transactions.
-- 2. Internal helper functions (balnora_has_access, balnora_is_owner_or_admin) revoked from client roles.
-- 3. Security definer wrappers (balnora_check_my_access, balnora_check_my_admin_access) derive identity via auth.uid().
-- 4. RLS policies call security definer wrappers, avoiding RLS execution permission denial.
-- 5. Calculate daily collections and payments using verified 'Asia/Kolkata' timezone boundaries.
-- 6. Permanent Free Access (zero subscription/payment checks).
-- ============================================================================

BEGIN;

-- 1. ENSURE IDEMPOTENCY COLUMNS EXIST SAFELY
ALTER TABLE public.balnora_transactions
ADD COLUMN IF NOT EXISTS idempotency_key UUID DEFAULT NULL;

ALTER TABLE public.balnora_transactions
ADD COLUMN IF NOT EXISTS payload_hash TEXT DEFAULT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS idx_balnora_tx_biz_idempotency
ON public.balnora_transactions(business_id, idempotency_key)
WHERE idempotency_key IS NOT NULL;

CREATE UNIQUE INDEX IF NOT EXISTS idx_balnora_tx_unique_reversal
ON public.balnora_transactions(business_id, reference_id)
WHERE transaction_type = 'REVERSAL';

-- Backfill payload_hash for existing idempotency rows
UPDATE public.balnora_transactions
SET payload_hash = md5(
    business_id::text || '|' ||
    party_type || '|' ||
    party_id::text || '|' ||
    transaction_type || '|' ||
    amount::text || '|' ||
    COALESCE(notes, '') || '|' ||
    COALESCE(reference_id::text, '')
)
WHERE idempotency_key IS NOT NULL AND payload_hash IS NULL;

-- 2. SECURITY DEFINER HELPER FUNCTIONS (Internal helpers, restricted to service_role)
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

-- Client-facing security definer wrappers deriving identity exclusively via auth.uid()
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
    END IF;
    RETURN public.balnora_has_access(p_business_id, v_uid);
END;
$$;

CREATE OR REPLACE FUNCTION public.balnora_check_my_admin_access(p_business_id UUID)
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
    END IF;
    RETURN public.balnora_is_owner_or_admin(p_business_id, v_uid);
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

-- 4. HARDENED TRANSACTION POSTING RPC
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
    END IF;

    p_transaction_type := upper(btrim(p_transaction_type));
    IF p_transaction_type NOT IN ('CREDIT_GIVEN', 'PAYMENT_RECEIVED', 'CREDIT_RECEIVED', 'PAYMENT_MADE', 'CORRECTION', 'REVERSAL') THEN
        RAISE EXCEPTION 'Invalid transaction type: %.', p_transaction_type;
    END IF;

    IF p_party_type = 'CUSTOMER' AND p_transaction_type IN ('CREDIT_RECEIVED', 'PAYMENT_MADE') THEN
        RAISE EXCEPTION 'Transaction type % is invalid for CUSTOMER ledger.', p_transaction_type;
    End IF;
    IF p_party_type = 'VENDOR' AND p_transaction_type IN ('CREDIT_GIVEN', 'PAYMENT_RECEIVED') THEN
        RAISE EXCEPTION 'Transaction type % is invalid for VENDOR ledger.', p_transaction_type;
    END IF;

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
        End IF;

        IF v_ref_tx.party_id <> p_party_id OR v_ref_tx.party_type <> p_party_type THEN
            RAISE EXCEPTION 'Reversal party does not match referenced transaction party.';
        End IF;

        IF v_ref_tx.transaction_type = 'REVERSAL' THEN
            RAISE EXCEPTION 'Cannot reverse a reversal transaction.';
        END IF;

        IF EXISTS (SELECT 1 FROM public.balnora_transactions WHERE reference_id = p_reference_id AND transaction_type = 'REVERSAL' AND (p_idempotency_key IS NULL OR idempotency_key <> p_idempotency_key)) THEN
            RAISE EXCEPTION 'Original transaction has already been reversed.';
        End IF;

        p_amount := v_ref_tx.amount;
    End IF;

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
            IF v_existing_tx.payload_hash <> v_payload_hash OR v_existing_tx.payload_hash IS NULL THEN
                RAISE EXCEPTION 'Idempotency conflict: Key % was already processed with a different payload or null hash.', p_idempotency_key;
            End IF;
            RETURN jsonb_build_object('success', true, 'transaction_id', v_existing_tx.id, 'idempotent_replay', true);
        END IF;
    END IF;

    IF p_party_type = 'CUSTOMER' THEN
        DECLARE
            v_is_archived BOOLEAN;
        BEGIN
            SELECT is_archived INTO v_is_archived FROM public.balnora_customers WHERE id = p_party_id AND business_id = p_business_id;
            IF NOT FOUND THEN
                RAISE EXCEPTION 'Specified party does not exist in this business ledger.';
            END IF;
            IF v_is_archived THEN
                RAISE EXCEPTION 'Cannot record transactions for an archived customer.';
            END IF;
        END;
    ELSE
        DECLARE
            v_is_archived BOOLEAN;
        BEGIN
            SELECT is_archived INTO v_is_archived FROM public.balnora_vendors WHERE id = p_party_id AND business_id = p_business_id;
            IF NOT FOUND THEN
                RAISE EXCEPTION 'Specified party does not exist in this business ledger.';
            END IF;
            IF v_is_archived THEN
                RAISE EXCEPTION 'Cannot record transactions for an archived vendor.';
            END IF;
        END;
    END IF;

    INSERT INTO public.balnora_transactions (
        business_id, party_type, party_id, transaction_type, amount, notes, reference_id, idempotency_key, payload_hash, created_by, created_at
    ) VALUES (
        p_business_id, p_party_type, p_party_id, p_transaction_type, p_amount, p_notes, p_reference_id, p_idempotency_key, v_payload_hash, v_caller_uid, NOW()
    ) RETURNING id INTO v_tx_id;

    RETURN jsonb_build_object('success', true, 'transaction_id', v_tx_id, 'idempotent_replay', false);
END;
$$;

-- 5. SECURE BALANCE & AGGREGATE SUMMARY RPCs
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
        END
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
                End
            ELSE 0.00
        END
    ), 0.00) INTO v_net
    FROM public.balnora_transactions t
    WHERE t.business_id = p_business_id AND t.party_type = 'VENDOR' AND t.party_id = p_vendor_id;

    RETURN v_opening + v_net;
END;
$$;

-- Aggregate financial summary using exact 'Asia/Kolkata' timezone boundaries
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
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL OR NOT public.balnora_has_access(p_business_id, v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: Unauthorized summary disclosure attempt.';
    End IF;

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
                    End
                ELSE 0.00
            END
        ) AS net_amt
        FROM public.balnora_transactions t
        WHERE t.business_id = p_business_id AND t.party_type = 'VENDOR'
        GROUP BY party_id
    ) t_sum ON v.id = t_sum.party_id
    WHERE v.business_id = p_business_id;

    -- Business local date boundaries using exact 'Asia/Kolkata' timezone conversion
    v_today_start :=
        (CURRENT_TIMESTAMP AT TIME ZONE 'Asia/Kolkata')::DATE
        ::TIMESTAMP
        AT TIME ZONE 'Asia/Kolkata';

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

-- 6. RESTRICT EXECUTE PERMISSIONS (Lock down internal helpers, grant client wrappers)
REVOKE EXECUTE ON FUNCTION public.balnora_is_owner_or_admin(UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.balnora_has_access(UUID, UUID) FROM PUBLIC, anon, authenticated;
REVOKE EXECUTE ON FUNCTION public.balnora_check_my_access(UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.balnora_check_my_admin_access(UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.balnora_get_customer_balance(UUID, UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.balnora_get_vendor_balance(UUID, UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.balnora_get_business_financial_summary(UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.balnora_grant_staff_access(UUID, UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.balnora_revoke_staff_access(UUID, UUID) FROM PUBLIC, anon;
REVOKE EXECUTE ON FUNCTION public.balnora_record_transaction(UUID, TEXT, UUID, TEXT, NUMERIC, TEXT, UUID, UUID) FROM PUBLIC, anon;

GRANT EXECUTE ON FUNCTION public.balnora_is_owner_or_admin(UUID, UUID) TO service_role;
GRANT EXECUTE ON FUNCTION public.balnora_has_access(UUID, UUID) TO service_role;
GRANT EXECUTE ON FUNCTION public.balnora_check_my_access(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.balnora_check_my_admin_access(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.balnora_get_customer_balance(UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.balnora_get_vendor_balance(UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.balnora_get_business_financial_summary(UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.balnora_grant_staff_access(UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.balnora_revoke_staff_access(UUID, UUID) TO authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.balnora_record_transaction(UUID, TEXT, UUID, TEXT, NUMERIC, TEXT, UUID, UUID) TO authenticated, service_role;

-- 7. RLS POLICIES & PRIVILEGES (Fully Audited)
ALTER TABLE public.balnora_customers ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.balnora_vendors ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.balnora_transactions ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.balnora_staff_access ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Balnora customers access policy" ON public.balnora_customers;
CREATE POLICY "Balnora customers access policy" ON public.balnora_customers
    FOR ALL TO authenticated
    USING (public.balnora_check_my_access(business_id))
    WITH CHECK (public.balnora_check_my_access(business_id));

DROP POLICY IF EXISTS "Balnora vendors access policy" ON public.balnora_vendors;
CREATE POLICY "Balnora vendors access policy" ON public.balnora_vendors
    FOR ALL TO authenticated
    USING (public.balnora_check_my_access(business_id))
    WITH CHECK (public.balnora_check_my_access(business_id));

DROP POLICY IF EXISTS "Balnora transactions access policy" ON public.balnora_transactions;
CREATE POLICY "Balnora transactions access policy" ON public.balnora_transactions
    FOR ALL TO authenticated
    USING (public.balnora_check_my_access(business_id))
    WITH CHECK (public.balnora_check_my_access(business_id));

DROP POLICY IF EXISTS "Balnora staff access policy" ON public.balnora_staff_access;
CREATE POLICY "Balnora staff access policy" ON public.balnora_staff_access
    FOR ALL TO authenticated
    USING (public.balnora_check_my_admin_access(business_id))
    WITH CHECK (public.balnora_check_my_admin_access(business_id));

-- Revoke direct mutations on transactions & staff access
REVOKE INSERT, UPDATE, DELETE ON public.balnora_transactions FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.balnora_transactions TO authenticated;

REVOKE INSERT, UPDATE, DELETE ON public.balnora_staff_access FROM PUBLIC, anon, authenticated;
GRANT SELECT ON public.balnora_staff_access TO authenticated;

COMMIT;
