-- REVIEW-ONLY MIGRATION 044: ARCHIVE / DELETE SUPPLIER RETURN RPC & PAYMENT LEDGER ARCHIVE GUARD
-- Description: Adds a secure platform RPC to archive pending, approved_for_return, or rejected supplier return requests
-- for Owner and Admin only, provided no physical handovers or refund payments have been recorded.
-- Also updates record_supplier_return_partial_payment with correct refund accounting (preserving agreed refund amount while tracking cumulative payments in ledger).
-- NOTE: Review-only script. Do not execute against production database without explicit approval.

--------------------------------------------------------------------------------
-- 1. RPC: DELETE / ARCHIVE SUPPLIER RETURN REQUEST
--------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.delete_supplier_return(
    p_business_id UUID,
    p_return_id UUID,
    p_reason TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_ret RECORD;
    v_handovers_count INT := 0;
    v_payments_count INT := 0;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_reason IS NULL OR btrim(p_reason) = '' THEN
        RAISE EXCEPTION 'A meaningful deletion/archive reason is required.';
    END IF;

    -- Authorize Owner or Admin only
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_uid
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
          AND lower(bm.role) IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can delete or archive supplier returns.';
    END IF;

    -- Lock supplier return row FOR UPDATE to serialize with concurrent payments/handovers
    SELECT * INTO v_ret FROM public.supplier_returns
    WHERE id = p_return_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier return request not found.';
    END IF;

    -- Explicitly reject NULL or invalid status before archiving
    IF v_ret.status IS NULL OR v_ret.status NOT IN ('pending', 'approved_for_return', 'rejected') THEN
        RAISE EXCEPTION 'Cannot archive supplier return request with status: %. Only pending, approved_for_return, and rejected requests may be archived.', v_ret.status;
    END IF;

    IF COALESCE(v_ret.total_handed_over_quantity, 0) > 0 THEN
        RAISE EXCEPTION 'Cannot archive supplier return request because physical handover has already been recorded.';
    END IF;

    -- Check if any physical handovers exist in supplier_return_handovers
    SELECT COUNT(*) INTO v_handovers_count
    FROM public.supplier_return_handovers
    WHERE supplier_return_id = p_return_id AND business_id = p_business_id;

    IF v_handovers_count > 0 THEN
        RAISE EXCEPTION 'Cannot archive supplier return request because physical handovers exist.';
    END IF;

    -- Check if any refund payments exist in supplier_return_payments OR legacy refund fields indicate received/paid refund
    SELECT COUNT(*) INTO v_payments_count
    FROM public.supplier_return_payments
    WHERE supplier_return_id = p_return_id AND business_id = p_business_id;

    IF v_payments_count > 0 OR v_ret.refund_status = 'received' OR COALESCE(v_ret.refund_amount, 0) > 0 OR v_ret.refund_received_date IS NOT NULL THEN
        RAISE EXCEPTION 'Cannot archive supplier return request because refund payments or legacy refund transactions have been recorded.';
    END IF;

    -- Archive the request (soft delete), releasing active return holds while preserving audit history
    UPDATE public.supplier_returns
    SET status = 'archived',
        notes = CONCAT(COALESCE(notes, ''), ' [Archived by admin. Reason: ', btrim(p_reason), ']'),
        updated_at = NOW()
    WHERE id = p_return_id AND business_id = p_business_id;

    RETURN jsonb_build_object(
        'success', true,
        'return_id', p_return_id,
        'status', 'archived'
    );
END;
$$;

REVOKE ALL ON FUNCTION public.delete_supplier_return(UUID, UUID, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_supplier_return(UUID, UUID, TEXT) TO authenticated, service_role;


--------------------------------------------------------------------------------
-- 2. RPC: RECORD SUPPLIER RETURN PARTIAL PAYMENT (Corrected Refund Accounting)
--------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.record_supplier_return_partial_payment(
    p_business_id UUID,
    p_return_id UUID,
    p_amount NUMERIC,
    p_payment_method TEXT DEFAULT 'CASH',
    p_payment_date DATE DEFAULT CURRENT_DATE,
    p_reference TEXT DEFAULT NULL,
    p_notes TEXT DEFAULT NULL,
    p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_ret RECORD;
    v_total_agreed NUMERIC := 0.00;
    v_total_paid NUMERIC := 0.00;
    v_balance_due NUMERIC := 0.00;
    v_new_payment_id UUID;
    v_new_status TEXT;
    v_norm_amount NUMERIC(12,2);
    v_payload_json JSONB;
    v_payload_hash TEXT;
    v_existing_payment RECORD;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    -- Authorize Owner or Admin only
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_uid
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
          AND lower(bm.role) IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can confirm supplier refund payments.';
    END IF;

    v_norm_amount := ROUND(COALESCE(p_amount, 0.00), 2);
    IF v_norm_amount <= 0 OR ((v_norm_amount)::TEXT IN ('NaN', 'Infinity', '-Infinity')) THEN
        RAISE EXCEPTION 'Payment amount must be a positive finite number.';
    END IF;

    IF p_payment_date IS NULL THEN
        RAISE EXCEPTION 'Payment date is required.';
    END IF;

    -- Lock supplier_return record FIRST to serialize with archive / handover operations
    SELECT * INTO v_ret FROM public.supplier_returns
    WHERE id = p_return_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier return request not found.';
    END IF;

    -- Immediately reject payment if return is archived
    IF v_ret.status = 'archived' THEN
        RAISE EXCEPTION 'Cannot record payment for an archived supplier return request.';
    END IF;

    -- Idempotency check BEFORE balance calculation and overpayment validation
    IF p_idempotency_key IS NOT NULL THEN
        v_payload_json := jsonb_build_object(
            'return_id', p_return_id,
            'amount', v_norm_amount,
            'payment_method', p_payment_method,
            'payment_date', p_payment_date,
            'reference', btrim(COALESCE(p_reference, '')),
            'notes', NULLIF(btrim(p_notes), '')
        );
        v_payload_hash := md5(v_payload_json::TEXT);

        SELECT * INTO v_existing_payment
        FROM public.supplier_return_payments
        WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

        IF v_existing_payment.id IS NOT NULL THEN
            IF v_existing_payment.supplier_return_id <> p_return_id OR v_existing_payment.business_id <> p_business_id THEN
                RAISE EXCEPTION 'Idempotency key collision: this key was already used for a different supplier return or business.';
            END IF;
            IF v_existing_payment.payload_hash IS DISTINCT FROM v_payload_hash THEN
                RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different payment payload.';
            END IF;

            RETURN jsonb_build_object(
                'success', true,
                'return_id', p_return_id,
                'payment_id', v_existing_payment.id,
                'duplicate_prevented', true
            );
        END IF;
    END IF;

    -- Authoritative agreed refund amount (v_ret.refund_amount represents agreed/expected monetary refund)
    v_total_agreed := ROUND(COALESCE(v_ret.refund_amount, 0.00), 2);

    -- Sum existing payments from ledger, taking into account historical legacy refund receipt if no ledger rows exist yet
    SELECT COALESCE(SUM(amount), 0.00) INTO v_total_paid
    FROM public.supplier_return_payments
    WHERE supplier_return_id = p_return_id AND business_id = p_business_id;

    IF v_total_paid = 0.00 AND v_ret.refund_status = 'received' THEN
        v_total_paid := COALESCE(v_ret.refund_amount, 0.00);
    END IF;

    v_balance_due := GREATEST(0.00, v_total_agreed - v_total_paid);

    IF v_norm_amount > v_balance_due + 0.001 THEN
        RAISE EXCEPTION 'Payment amount (₹%) exceeds remaining balance due (₹%).', v_norm_amount, v_balance_due;
    END IF;

    -- Record payment entry in ledger
    INSERT INTO public.supplier_return_payments (
        business_id, supplier_return_id, amount, payment_method, payment_date,
        reference, notes, idempotency_key, payload_hash, created_by
    ) VALUES (
        p_business_id, p_return_id, v_norm_amount, p_payment_method, p_payment_date,
        NULLIF(btrim(p_reference), ''), NULLIF(btrim(p_notes), ''), p_idempotency_key, v_payload_hash, v_uid
    ) RETURNING id INTO v_new_payment_id;

    v_total_paid := v_total_paid + v_norm_amount;
    IF v_total_paid >= v_total_agreed THEN
        v_new_status := 'received';
    ELSE
        v_new_status := 'partial';
    END IF;

    -- Update refund status without overwriting authoritative agreed refund amount (refund_amount)
    UPDATE public.supplier_returns
    SET refund_status = v_new_status,
        refund_received_date = CASE WHEN v_new_status = 'received' THEN COALESCE(p_payment_date, CURRENT_DATE) ELSE refund_received_date END,
        updated_at = NOW()
    WHERE id = p_return_id AND business_id = p_business_id;

    RETURN jsonb_build_object(
        'success', true,
        'return_id', p_return_id,
        'payment_id', v_new_payment_id,
        'refund_status', v_new_status,
        'total_paid', v_total_paid,
        'agreed_amount', v_total_agreed,
        'balance_due', GREATEST(0.00, v_total_agreed - v_total_paid)
    );
END;
$$;

REVOKE ALL ON FUNCTION public.record_supplier_return_partial_payment(UUID, UUID, NUMERIC, TEXT, DATE, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_supplier_return_partial_payment(UUID, UUID, NUMERIC, TEXT, DATE, TEXT, TEXT, UUID) TO authenticated, service_role;
