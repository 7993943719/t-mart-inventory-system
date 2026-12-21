-- ============================================================================
-- REVIEW-ONLY MIGRATION 116: BALNORA ATOMIC TRANSACTION EDITING RPC
-- ============================================================================
-- Defines balnora_edit_transaction RPC to atomically reverse original transaction
-- and insert corrected transaction while preserving full audit history.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.balnora_edit_transaction(
    p_business_id UUID,
    p_party_type TEXT,
    p_party_id UUID,
    p_original_transaction_id UUID,
    p_new_amount NUMERIC,
    p_new_notes TEXT DEFAULT NULL,
    p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_orig_tx record;
    v_reversal_tx_id UUID;
    v_correction_tx_id UUID;
    v_reversal_res JSONB;
    v_correction_res JSONB;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL OR NOT public.balnora_has_access(p_business_id, v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: User does not have Balnora access for this business.';
    END IF;

    p_party_type := upper(btrim(p_party_type));
    IF p_party_type NOT IN ('CUSTOMER', 'VENDOR') THEN
        RAISE EXCEPTION 'Invalid party type: %. Must be CUSTOMER or VENDOR.', p_party_type;
    END IF;

    -- Lock and verify original transaction
    SELECT * INTO v_orig_tx
    FROM public.balnora_transactions
    WHERE id = p_original_transaction_id
      AND business_id = p_business_id
      AND party_type = p_party_type
      AND party_id = p_party_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Original transaction not found or does not belong to this party and business.';
    END IF;

    IF v_orig_tx.transaction_type = 'REVERSAL' THEN
        RAISE EXCEPTION 'Reversal transactions cannot be edited.';
    END IF;

    IF EXISTS (SELECT 1 FROM public.balnora_transactions WHERE reference_id = p_original_transaction_id AND transaction_type = 'REVERSAL') THEN
        RAISE EXCEPTION 'This transaction has already been reversed or edited and cannot be edited again.';
    END IF;

    IF p_new_amount IS NULL OR p_new_amount <= 0.00 OR (p_new_amount)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION 'New transaction amount must be a positive finite number.';
    END IF;

    -- Step 1: Record Reversal of original transaction
    SELECT public.balnora_record_transaction(
        p_business_id,
        p_party_type,
        p_party_id,
        'REVERSAL',
        v_orig_tx.amount,
        COALESCE(p_new_notes, 'Edit correction reversal for #' || substr(p_original_transaction_id::text, 1, 8)),
        p_original_transaction_id,
        CASE WHEN p_idempotency_key IS NOT NULL THEN md5('rev|' || p_idempotency_key::text)::uuid ELSE NULL END
    ) INTO v_reversal_res;

    IF (v_reversal_res->>'success')::boolean IS NOT true THEN
        RAISE EXCEPTION 'Atomic reversal step failed: %', v_reversal_res->>'error';
    END IF;

    v_reversal_tx_id := (v_reversal_res->>'transaction_id')::UUID;

    -- Step 2: Record Corrected Transaction
    SELECT public.balnora_record_transaction(
        p_business_id,
        p_party_type,
        p_party_id,
        v_orig_tx.transaction_type, -- Preserve original type (CREDIT_GIVEN or PAYMENT_RECEIVED)
        p_new_amount,
        p_new_notes,
        p_original_transaction_id,
        p_idempotency_key
    ) INTO v_correction_res;

    IF (v_correction_res->>'success')::boolean IS NOT true THEN
        RAISE EXCEPTION 'Atomic correction step failed: %', v_correction_res->>'error';
    END IF;

    v_correction_tx_id := (v_correction_res->>'transaction_id')::UUID;

    RETURN jsonb_build_object(
        'success', true,
        'reversal_transaction_id', v_reversal_tx_id,
        'correction_transaction_id', v_correction_tx_id
    );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.balnora_edit_transaction(UUID, TEXT, UUID, UUID, NUMERIC, TEXT, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.balnora_edit_transaction(UUID, TEXT, UUID, UUID, NUMERIC, TEXT, UUID) TO authenticated, service_role;

COMMIT;
