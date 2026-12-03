-- ============================================================================
-- REVIEW-ONLY ROLLBACK MIGRATION 120 (REVISION 4): BALNORA CUSTOMER ARCHIVE
-- ============================================================================
-- Safe non-destructive rollback:
-- 1. Drops balnora_archive_customer RPC.
-- 2. Restores the exact previous balnora_record_transaction definition (from Migration 114) without archive checks.
-- 3. Preserves pre-existing customer archive states (never blindly unarchives everyone).
-- 4. Preserves all transaction history, audit records, and historical balances.
-- ============================================================================

BEGIN;

DROP FUNCTION IF EXISTS public.balnora_archive_customer(UUID, UUID, BOOLEAN);

-- Note: We intentionally do NOT execute an unconditional UPDATE ... SET is_archived = false
-- to preserve pre-existing archive states that existed prior to Migration 120.

-- Restore exact previous balnora_record_transaction definition from Migration 114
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
    END IF;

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
        END IF;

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

REVOKE EXECUTE ON FUNCTION public.balnora_record_transaction(UUID, TEXT, UUID, TEXT, NUMERIC, TEXT, UUID, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.balnora_record_transaction(UUID, TEXT, UUID, TEXT, NUMERIC, TEXT, UUID, UUID) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
