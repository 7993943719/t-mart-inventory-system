-- ============================================================================
-- FORWARD-ONLY REVIEW MIGRATION 060: SUPPLIER RETURN VENDOR APPROVAL & V_BILL FIX
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITH EXPLICIT APPROVAL.
-- ============================================================================

BEGIN;

--------------------------------------------------------------------------------
-- 1. RPC: APPROVE OR REJECT SUPPLIER RETURN REQUEST (Vendor Selection & Safe v_bill)
--------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.approve_supplier_return(
    p_business_id UUID,
    p_return_id UUID,
    p_action TEXT,
    p_approved_quantity NUMERIC DEFAULT NULL,
    p_supplier_name TEXT DEFAULT NULL,
    p_rejection_reason TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_ret RECORD;
    v_bill public.purchase_bills%ROWTYPE;
    v_has_bill BOOLEAN := FALSE;
    v_item RECORD;
    v_line_qty NUMERIC := 0;
    v_already_committed NUMERIC := 0;
    v_app_qty NUMERIC(12,3);
    v_final_supplier TEXT;
    v_current_stock NUMERIC;
    v_batch RECORD;
    v_batch_held NUMERIC;
    v_total_batch_qty NUMERIC := 0;
    v_unbatched_stock NUMERIC := 0;
    v_unbatched_active_holds NUMERIC := 0;
BEGIN
    IF v_uid IS NULL THEN RAISE EXCEPTION 'Authentication required.'; END IF;

    IF p_action IS NULL OR lower(btrim(p_action)) NOT IN ('approved_for_return', 'rejected') THEN
        RAISE EXCEPTION 'Invalid action. Must be "approved_for_return" or "rejected".';
    END IF;

    IF lower(btrim(p_action)) = 'rejected' AND (p_rejection_reason IS NULL OR btrim(p_rejection_reason) = '') THEN
        RAISE EXCEPTION 'A valid non-empty rejection reason is required when rejecting a return request.';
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
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can approve or reject supplier returns.';
    END IF;

    -- Lock supplier_returns record FOR UPDATE FIRST (Actual Lock Order: supplier_returns -> purchase_bills -> products -> product_batches)
    SELECT * INTO v_ret FROM public.supplier_returns
    WHERE id = p_return_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN RAISE EXCEPTION 'Supplier return request not found.'; END IF;
    IF v_ret.status <> 'pending' THEN RAISE EXCEPTION 'Supplier return request has already been processed (status: %).', v_ret.status; END IF;

    -- Lock and retrieve purchase bill if present
    IF v_ret.purchase_bill_id IS NOT NULL THEN
        SELECT * INTO v_bill FROM public.purchase_bills
        WHERE id = v_ret.purchase_bill_id AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Purchase bill not found or belongs to another business.';
        END IF;
        v_has_bill := TRUE;
    END IF;

    -- Supplier selection rules:
    -- 1. Bill-Linked Supplier: If v_has_bill is TRUE, v_final_supplier comes EXCLUSIVELY from v_bill.supplier_name.
    --    Never fall back to p_supplier_name or v_ret.supplier_name when a purchase bill exists.
    -- 2. Bill-Less Supplier: If v_has_bill is FALSE, use valid p_supplier_name first, falling back to valid v_ret.supplier_name.
    v_final_supplier := NULL;
    IF v_has_bill THEN
        IF v_bill.supplier_name IS NOT NULL AND btrim(v_bill.supplier_name) <> '' AND lower(btrim(v_bill.supplier_name)) <> 'unassigned vendor' THEN
            v_final_supplier := btrim(v_bill.supplier_name);
        END IF;
    ELSE
        IF p_supplier_name IS NOT NULL AND btrim(p_supplier_name) <> '' AND lower(btrim(p_supplier_name)) <> 'unassigned vendor' THEN
            v_final_supplier := btrim(p_supplier_name);
        ELSIF v_ret.supplier_name IS NOT NULL AND btrim(v_ret.supplier_name) <> '' AND lower(btrim(v_ret.supplier_name)) <> 'unassigned vendor' THEN
            v_final_supplier := btrim(v_ret.supplier_name);
        END IF;
    END IF;

    IF lower(btrim(p_action)) = 'approved_for_return' THEN
        -- Enforce mandatory vendor validation on approval (rejects NULL, blank, or case variations of 'Unassigned Vendor')
        IF v_final_supplier IS NULL OR btrim(v_final_supplier) = '' OR lower(btrim(v_final_supplier)) = 'unassigned vendor' THEN
            RAISE EXCEPTION 'A valid assigned supplier/vendor name is required before approving a supplier return.';
        END IF;

        -- Acquire transaction-level advisory lock using business_id and normalized supplier name to prevent concurrent duplicate insertion race conditions
        PERFORM pg_advisory_xact_lock(hashtextextended(p_business_id::TEXT || lower(btrim(v_final_supplier)), 0));

        -- Safe lookup-or-insert for supplier record without requiring a unique index on public.suppliers
        IF NOT EXISTS (
            SELECT 1 FROM public.suppliers
            WHERE business_id = p_business_id
              AND lower(btrim(name)) = lower(btrim(v_final_supplier))
        ) THEN
            INSERT INTO public.suppliers (business_id, name)
            VALUES (p_business_id, v_final_supplier);
        END IF;

        v_app_qty := ROUND(COALESCE(p_approved_quantity, v_ret.quantity), 3);
        IF v_app_qty <= 0 THEN RAISE EXCEPTION 'Approved quantity must be greater than zero.'; END IF;
        IF v_app_qty > v_ret.quantity THEN RAISE EXCEPTION 'Approved quantity (%) cannot exceed requested quantity (%).', v_app_qty, v_ret.quantity; END IF;

        -- Lock product row FOR UPDATE
        SELECT stock_quantity INTO v_current_stock FROM public.products WHERE id = v_ret.product_id AND business_id = p_business_id FOR UPDATE;
        IF v_current_stock IS NULL THEN RAISE EXCEPTION 'Product not found in the selected business.'; END IF;

        IF v_ret.batch_id IS NOT NULL THEN
            SELECT * INTO v_batch FROM public.product_batches WHERE id = v_ret.batch_id AND product_id = v_ret.product_id AND business_id = p_business_id FOR UPDATE;
            IF NOT FOUND THEN RAISE EXCEPTION 'Associated product batch was not found.'; END IF;

            v_batch_held := GREATEST(0.000, public.get_batch_active_return_holds(p_business_id, v_ret.batch_id) - v_ret.quantity);
            IF v_app_qty > (v_batch.remaining_quantity - v_batch_held) THEN
                RAISE EXCEPTION 'Approved quantity (%) exceeds available unreserved batch stock (%).', v_app_qty, (v_batch.remaining_quantity - v_batch_held);
            END IF;
        ELSE
            SELECT COALESCE(SUM(remaining_quantity), 0) INTO v_total_batch_qty FROM public.product_batches WHERE product_id = v_ret.product_id AND business_id = p_business_id;
            v_unbatched_stock := GREATEST(0, v_current_stock - v_total_batch_qty);

            SELECT COALESCE(SUM(
                CASE
                    WHEN status = 'pending' THEN quantity
                    WHEN status = 'approved_for_return' THEN GREATEST(0.000, COALESCE(approved_quantity, quantity) - COALESCE(total_handed_over_quantity, 0.000))
                    ELSE 0.000
                END
            ), 0.000) INTO v_unbatched_active_holds
            FROM public.supplier_returns
            WHERE business_id = p_business_id AND product_id = v_ret.product_id AND batch_id IS NULL AND status IN ('pending', 'approved_for_return') AND id <> p_return_id;

            IF v_app_qty > (v_unbatched_stock - v_unbatched_active_holds) THEN
                RAISE EXCEPTION 'Approved quantity (%) exceeds available unbatched stock (%).', v_app_qty, (v_unbatched_stock - v_unbatched_active_holds);
            END IF;
        END IF;

        -- Guard every v_bill field access using v_has_bill
        IF v_has_bill AND v_bill.items IS NOT NULL AND jsonb_typeof(v_bill.items) = 'array' THEN
            FOR v_item IN SELECT value FROM jsonb_array_elements(v_bill.items)
            LOOP
                IF (v_item.value->>'product_id')::UUID = v_ret.product_id THEN
                    v_line_qty := v_line_qty + COALESCE((v_item.value->>'quantity')::NUMERIC, 0);
                END IF;
            END LOOP;

            IF v_line_qty > 0 THEN
                SELECT COALESCE(SUM(COALESCE(approved_quantity, quantity)), 0) INTO v_already_committed
                FROM public.supplier_returns
                WHERE purchase_bill_id = v_ret.purchase_bill_id AND product_id = v_ret.product_id AND id <> p_return_id AND status IN ('pending', 'approved_for_return', 'confirmed', 'returned_to_vendor');

                IF (v_already_committed + v_app_qty) > v_line_qty THEN
                    RAISE EXCEPTION 'Over-return prevention: Total approved return commitments (%) exceed original bill purchased quantity (%).', (v_already_committed + v_app_qty), v_line_qty;
                END IF;
            END IF;
        END IF;
    ELSE
        v_app_qty := 0.000;
    END IF;

    UPDATE public.supplier_returns
    SET status = lower(btrim(p_action)),
        supplier_name = CASE WHEN lower(btrim(p_action)) = 'approved_for_return' THEN v_final_supplier ELSE supplier_returns.supplier_name END,
        original_requested_quantity = COALESCE(original_requested_quantity, quantity),
        approved_quantity = CASE WHEN lower(btrim(p_action)) = 'approved_for_return' THEN v_app_qty ELSE 0.000 END,
        notes = CASE WHEN lower(btrim(p_action)) = 'rejected' AND p_rejection_reason IS NOT NULL AND btrim(p_rejection_reason) <> '' THEN CONCAT(COALESCE(notes, ''), ' [Rejection reason: ', btrim(p_rejection_reason), ']') ELSE notes END,
        reviewed_by = v_uid,
        reviewed_at = NOW(),
        updated_at = NOW()
    WHERE id = p_return_id AND business_id = p_business_id;

    RETURN jsonb_build_object('success', true, 'return_id', p_return_id, 'status', lower(btrim(p_action)), 'approved_quantity', v_app_qty, 'supplier_name', CASE WHEN lower(btrim(p_action)) = 'approved_for_return' THEN v_final_supplier ELSE v_ret.supplier_name END);
END;
$$;

ALTER FUNCTION public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC, TEXT, TEXT) OWNER TO postgres;
REVOKE ALL ON FUNCTION public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC, TEXT, TEXT) TO authenticated, postgres, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
