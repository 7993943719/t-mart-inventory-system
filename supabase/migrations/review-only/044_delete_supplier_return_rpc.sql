-- REVIEW-ONLY MIGRATION 044: ARCHIVE / DELETE SUPPLIER RETURN RPC
-- Description: Adds a secure platform RPC to archive/delete pending or approved supplier return requests
-- for Owner and Admin only, provided no physical handovers or refund payments have been recorded.
-- Soft-deletes/archives by setting status to 'archived', releasing active return holds while preserving audit history.
-- NOTE: Review-only script. Do not execute against production database without explicit approval.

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

    -- Lock supplier return row FOR UPDATE
    SELECT * INTO v_ret FROM public.supplier_returns
    WHERE id = p_return_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier return request not found.';
    END IF;

    -- Prevent deletion of completed/returned requests
    IF v_ret.status IN ('returned_to_vendor', 'confirmed', 'archived', 'rejected') THEN
        RAISE EXCEPTION 'Cannot delete supplier return request with status: %.', v_ret.status;
    END IF;

    IF COALESCE(v_ret.total_handed_over_quantity, 0) > 0 THEN
        RAISE EXCEPTION 'Cannot delete supplier return request because physical handover has already been recorded.';
    END IF;

    -- Check if any physical handovers have been recorded
    SELECT COUNT(*) INTO v_handovers_count
    FROM public.supplier_return_handovers
    WHERE supplier_return_id = p_return_id AND business_id = p_business_id;

    IF v_handovers_count > 0 THEN
        RAISE EXCEPTION 'Cannot delete supplier return request because physical handovers exist.';
    END IF;

    -- Check if any refund payments have been recorded
    SELECT COUNT(*) INTO v_payments_count
    FROM public.supplier_return_payments
    WHERE supplier_return_id = p_return_id AND business_id = p_business_id;

    IF v_payments_count > 0 THEN
        RAISE EXCEPTION 'Cannot delete supplier return request because refund payments have been recorded.';
    END IF;

    -- Archive the request (soft delete), releasing active return holds while preserving audit history
    UPDATE public.supplier_returns
    SET status = 'archived',
        notes = CONCAT(COALESCE(notes, ''), ' [Archived by admin. Reason: ', COALESCE(NULLIF(btrim(p_reason), ''), 'No reason provided'), ']'),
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
