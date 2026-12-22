-- ============================================================================
-- REVIEW-ONLY MIGRATION 117: BALNORA DELETE / VOID TRANSACTION RPC
-- ============================================================================
-- Defines balnora_delete_transaction RPC to safely void/reverse a transaction
-- while preserving the original record and its audit history.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.balnora_delete_transaction(
    p_business_id UUID,
    p_party_type TEXT,
    p_party_id UUID,
    p_transaction_id UUID,
    p_idempotency_key UUID DEFAULT NULL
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

    IF p_idempotency_key IS NOT NULL THEN
        v_lock_key := ('x' || substr(md5(p_business_id::text || '|' || p_idempotency_key::text), 1, 16))::bit(64)::bigint;
        PERFORM pg_advisory_xact_lock(v_lock_key);
    END IF;

    -- Lock and verify transaction
    SELECT * INTO v_tx
    FROM public.balnora_transactions
    WHERE id = p_transaction_id
      AND business_id = p_business_id
      AND party_type = p_party_type
      AND party_id = p_party_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Transaction not found or does not belong to this party and business.';
    END IF;

    IF v_tx.transaction_type = 'REVERSAL' THEN
        RAISE EXCEPTION 'Reversal transactions cannot be deleted.';
    END IF;

    IF EXISTS (SELECT 1 FROM public.balnora_transactions WHERE reference_id = p_transaction_id AND transaction_type = 'REVERSAL') THEN
        RAISE EXCEPTION 'This transaction has already been deleted or reversed.';
    END IF;

    -- Atomically record a reversal (voiding the transaction without physical deletion)
    SELECT public.balnora_record_transaction(
        p_business_id,
        p_party_type,
        p_party_id,
        'REVERSAL',
        v_tx.amount,
        'Deleted by user audit action for transaction #' || substr(p_transaction_id::text, 1, 8),
        p_transaction_id,
        COALESCE(p_idempotency_key, gen_random_uuid())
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

REVOKE EXECUTE ON FUNCTION public.balnora_delete_transaction(UUID, TEXT, UUID, UUID, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.balnora_delete_transaction(UUID, TEXT, UUID, UUID, UUID) TO authenticated, service_role;

COMMIT;
