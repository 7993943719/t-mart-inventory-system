-- ============================================================================
-- REVIEW-ONLY MIGRATION 118: ALIGN BALNORA RPC SIGNATURES WITH PRODUCTION
-- ============================================================================
-- Aligns local database RPC signatures for balnora_edit_transaction and
-- balnora_delete_transaction with the actual production signatures.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.balnora_edit_transaction(
    p_business_id UUID,
    p_transaction_id UUID,
    p_new_amount NUMERIC,
    p_new_notes TEXT DEFAULT NULL,
    p_reason TEXT DEFAULT 'Transaction correction'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_orig_tx record;
    v_reversal_res JSONB;
    v_correction_res JSONB;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL OR NOT public.balnora_has_access(p_business_id, v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: User does not have Balnora access for this business.';
    End IF;

    -- Lock and verify original transaction
    SELECT * INTO v_orig_tx
    FROM public.balnora_transactions
    WHERE id = p_transaction_id
      AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Original transaction not found or does not belong to this business.';
    END IF;

    IF v_orig_tx.transaction_type = 'REVERSAL' THEN
        RAISE EXCEPTION 'Reversal transactions cannot be edited.';
    END IF;

    IF EXISTS (SELECT 1 FROM public.balnora_transactions WHERE reference_id = p_transaction_id AND transaction_type = 'REVERSAL') THEN
        RAISE EXCEPTION 'This transaction has already been reversed or edited and cannot be edited again.';
    END IF;

    IF p_new_amount IS NULL OR p_new_amount <= 0.00 OR (p_new_amount)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION 'New transaction amount must be a positive finite number.';
    END IF;

    -- Step 1: Record Reversal of original transaction
    SELECT public.balnora_record_transaction(
        p_business_id,
        v_orig_tx.party_type,
        v_orig_tx.party_id,
        'REVERSAL',
        v_orig_tx.amount,
        COALESCE(p_reason, 'Edit reversal for #' || substr(p_transaction_id::text, 1, 8)),
        p_transaction_id,
        gen_random_uuid()
    ) INTO v_reversal_res;

    IF (v_reversal_res->>'success')::boolean IS NOT true THEN
        RAISE EXCEPTION 'Atomic reversal step failed: %', v_reversal_res->>'error';
    END IF;

    -- Step 2: Record Corrected Transaction
    SELECT public.balnora_record_transaction(
        p_business_id,
        v_orig_tx.party_type,
        v_orig_tx.party_id,
        v_orig_tx.transaction_type,
        p_new_amount,
        p_new_notes,
        p_transaction_id,
        gen_random_uuid()
    ) INTO v_correction_res;

    IF (v_correction_res->>'success')::boolean IS NOT true THEN
        RAISE EXCEPTION 'Atomic correction step failed: %', v_correction_res->>'error';
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'reversal_transaction_id', v_reversal_res->>'transaction_id',
        'correction_transaction_id', v_correction_res->>'transaction_id'
    );
END;
$$;

CREATE OR REPLACE FUNCTION public.balnora_delete_transaction(
    p_business_id UUID,
    p_transaction_id UUID,
    p_reason TEXT DEFAULT 'Transaction deleted'
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_tx record;
    v_reversal_res JSONB;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL OR NOT public.balnora_has_access(p_business_id, v_caller_uid) THEN
        RAISE EXCEPTION 'Access denied: User does not have Balnora access for this business.';
    End IF;

    -- Lock and verify transaction
    SELECT * INTO v_tx
    FROM public.balnora_transactions
    WHERE id = p_transaction_id
      AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Transaction not found or does not belong to this business.';
    END IF;

    IF v_tx.transaction_type = 'REVERSAL' THEN
        RAISE EXCEPTION 'Reversal transactions cannot be deleted.';
    END IF;

    IF EXISTS (SELECT 1 FROM public.balnora_transactions WHERE reference_id = p_transaction_id AND transaction_type = 'REVERSAL') THEN
        RAISE EXCEPTION 'This transaction has already been deleted or reversed.';
    End IF;

    -- Atomically record a reversal (voiding the transaction without physical deletion)
    SELECT public.balnora_record_transaction(
        p_business_id,
        v_tx.party_type,
        v_tx.party_id,
        'REVERSAL',
        v_tx.amount,
        COALESCE(p_reason, 'Deleted by user for transaction #' || substr(p_transaction_id::text, 1, 8)),
        p_transaction_id,
        gen_random_uuid()
    ) INTO v_reversal_res;

    IF (v_reversal_res->>'success')::boolean IS NOT true THEN
        RAISE EXCEPTION 'Deletion reversal failed: %', v_reversal_res->>'error';
    END IF;

    RETURN jsonb_build_object(
        'success', true,
        'reversal_transaction_id', v_reversal_res->>'transaction_id'
    );
END;
$$;

REVOKE EXECUTE ON FUNCTION public.balnora_edit_transaction(UUID, UUID, NUMERIC, TEXT, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.balnora_edit_transaction(UUID, UUID, NUMERIC, TEXT, TEXT) TO authenticated, service_role;

REVOKE EXECUTE ON FUNCTION public.balnora_delete_transaction(UUID, UUID, TEXT) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.balnora_delete_transaction(UUID, UUID, TEXT) TO authenticated, service_role;

COMMIT;
