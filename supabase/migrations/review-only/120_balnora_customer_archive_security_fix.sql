-- ============================================================================
-- REVIEW-ONLY MIGRATION 120 (REVISION 4): BALNORA CUSTOMER ARCHIVE & SECURITY FIX
-- ============================================================================
-- 1. Ensures is_archived column exists on public.balnora_customers with index.
-- 2. Defines balnora_archive_customer with SELECT FOR UPDATE row locking and Owner/Admin auth.
-- 3. Defines balnora_record_transaction with robust reversal duplicate detection (independent of idempotency key),
--    idempotency replay lookup BEFORE duplicate reversal check, exact reversal amount derivation before checks,
--    advisory locking, and customer archive blocking.
-- ============================================================================

BEGIN;

-- 1. ADD IS_ARCHIVED COLUMN & INDEX
ALTER TABLE public.balnora_customers
ADD COLUMN IF NOT EXISTS is_archived BOOLEAN NOT NULL DEFAULT false;

CREATE INDEX IF NOT EXISTS idx_balnora_customers_archived
ON public.balnora_customers(business_id, is_archived);

-- 2. SECURE ARCHIVE / RESTORE RPC WITH ROW LOCKING & FAIL-CLOSED AUTH
CREATE OR REPLACE FUNCTION public.balnora_archive_customer(
    p_business_id UUID,
    p_customer_id UUID,
    p_is_archived BOOLEAN
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_cust record;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL OR NOT (public.balnora_check_my_admin_access(p_business_id) IS TRUE) THEN
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can archive or restore customer accounts.';
    End IF;

    -- Lock customer record with FOR UPDATE to serialize concurrent archive/transaction operations
    SELECT * INTO v_cust
    FROM public.balnora_customers
    WHERE id = p_customer_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Customer not found or belongs to another business.';
    END IF;

    UPDATE public.balnora_customers
    SET is_archived = p_is_archived,
        updated_at = NOW()
    WHERE id = p_customer_id AND business_id = p_business_id;

    RETURN jsonb_build_object('success', true, 'customer_id', p_customer_id, 'is_archived', p_is_archived);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.balnora_archive_customer(UUID, UUID, BOOLEAN) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.balnora_archive_customer(UUID, UUID, BOOLEAN) TO authenticated, service_role;

-- 3. HARDENED TRANSACTION POSTING RPC (REVISION 4)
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
    v_existing_tx record;
    v_ref_tx record;
    v_payload_hash TEXT;
    v_lock_key BIGINT;
    v_customer record;
    v_party_exists BOOLEAN := false;
BEGIN
    -- Fail-closed authentication & authorization check
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL OR NOT (public.balnora_has_access(p_business_id, v_caller_uid) IS TRUE) THEN
        RAISE EXCEPTION 'Access denied: User does not have Balnora access for this business.';
    END IF;

    -- Validate required input parameters
    IF p_business_id IS NULL OR p_party_id IS NULL OR p_party_type IS NULL OR p_transaction_type IS NULL THEN
        RAISE EXCEPTION 'Invalid input: business_id, party_id, party_type, and transaction_type are required.';
    END IF;

    p_party_type := upper(btrim(p_party_type));
    IF p_party_type NOT IN ('CUSTOMER', 'VENDOR') THEN
        RAISE EXCEPTION 'Invalid party type: %. Must be CUSTOMER or VENDOR.', p_party_type;
    END IF;

    p_transaction_type := upper(btrim(p_transaction_type));
    IF p_transaction_type NOT IN ('CREDIT_GIVEN', 'PAYMENT_RECEIVED', 'CREDIT_RECEIVED', 'PAYMENT_MADE', 'CORRECTION', 'REVERSAL') THEN
        RAISE EXCEPTION 'Invalid transaction type: %.', p_transaction_type;
    END IF;

    -- Handle Reversal Validation & Exact Amount Derivation BEFORE payload hash & amount checks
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
        END IF;

        IF v_ref_tx.transaction_type = 'REVERSAL' THEN
            RAISE EXCEPTION 'Cannot reverse a reversal transaction.';
        END IF;

        -- Derive exact original amount
        p_amount := v_ref_tx.amount;
    END IF;

    IF p_amount IS NULL OR (p_amount)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION 'Transaction amount must be a finite number.';
    END IF;

    IF p_transaction_type <> 'CORRECTION' AND p_amount <= 0.00 THEN
        RAISE EXCEPTION 'Transaction amount must be a positive number for non-correction types.';
    End IF;
    IF p_transaction_type = 'CORRECTION' AND p_amount = 0.00 THEN
        RAISE EXCEPTION 'Correction amount cannot be zero.';
    END IF;

    -- Compute historical payload hash format
    v_payload_hash := md5(
        p_business_id::text || '|' ||
        p_party_type || '|' ||
        p_party_id::text || '|' ||
        p_transaction_type || '|' ||
        p_amount::text || '|' ||
        COALESCE(p_notes, '') || '|' ||
        COALESCE(p_reference_id::text, '')
    );

    IF v_payload_hash IS NULL THEN
        RAISE EXCEPTION 'Generated payload hash cannot be null.';
    END IF;

    -- 1. Perform Idempotency Replay Lookup BEFORE duplicate reversal check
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

    -- 2. Perform duplicate reversal check for new requests (after idempotency replay check)
    IF p_transaction_type = 'REVERSAL' THEN
        IF EXISTS (
            SELECT 1 FROM public.balnora_transactions
            WHERE business_id = p_business_id
              AND reference_id = p_reference_id
              AND transaction_type = 'REVERSAL'
        ) THEN
            RAISE EXCEPTION 'Original transaction has already been reversed.';
        END IF;
    END IF;

    -- Lock customer record with FOR UPDATE to serialize transaction posting against archive operations
    IF p_party_type = 'CUSTOMER' THEN
        SELECT * INTO v_customer
        FROM public.balnora_customers
        WHERE id = p_party_id AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Specified customer does not exist in this business ledger.';
        END IF;

        IF v_customer.is_archived AND p_transaction_type NOT IN ('REVERSAL', 'CORRECTION') THEN
            RAISE EXCEPTION 'Cannot record transactions for an archived customer.';
        END IF;
    ELSE
        SELECT EXISTS (SELECT 1 FROM public.balnora_vendors WHERE id = p_party_id AND business_id = p_business_id) INTO v_party_exists;
        IF NOT v_party_exists THEN
            RAISE EXCEPTION 'Specified vendor does not exist in this business ledger.';
        END IF;
    END IF;

    IF p_party_type = 'CUSTOMER' AND p_transaction_type IN ('CREDIT_RECEIVED', 'PAYMENT_MADE') THEN
        RAISE EXCEPTION 'Transaction type % is invalid for CUSTOMER ledger.', p_transaction_type;
    End IF;
    IF p_party_type = 'VENDOR' AND p_transaction_type IN ('CREDIT_GIVEN', 'PAYMENT_RECEIVED') THEN
        RAISE EXCEPTION 'Transaction type % is invalid for VENDOR ledger.', p_transaction_type;
    END IF;

    INSERT INTO public.balnora_transactions (
        business_id, party_type, party_id, transaction_type, amount, notes, reference_id, idempotency_key, payload_hash, created_by, created_at
    ) VALUES (
        p_business_id, p_party_type, p_party_id, p_transaction_type, p_amount, p_notes, p_reference_id, p_idempotency_key, v_payload_hash, v_caller_uid, NOW()
    ) RETURNING id INTO v_tx_id;

    RETURN jsonb_build_object('success', true, 'transaction_id', v_tx_id, 'idempotent_replay', false);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.balnora_record_transaction(UUID, TEXT, UUID, TEXT, NUMERIC, TEXT, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.balnora_record_transaction(UUID, TEXT, UUID, TEXT, NUMERIC, TEXT, UUID, UUID) TO authenticated, service_role;

COMMIT;

NOTIFY pgrst, 'reload schema';
