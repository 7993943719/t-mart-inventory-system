-- ============================================================================
-- FORWARD-ONLY REVIEW MIGRATION 046: FIX SUPPLIER RETURN UNASSIGNED BILL ERROR
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT EXPLICIT APPROVAL.
-- ============================================================================

BEGIN;

-- Safe drop of obsolete function overloads to prevent PostgREST ambiguity
DROP FUNCTION IF EXISTS public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC);
DROP FUNCTION IF EXISTS public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC, TEXT);
DROP FUNCTION IF EXISTS public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC, TEXT, TEXT);

--------------------------------------------------------------------------------
-- RPC: APPROVE OR REJECT SUPPLIER RETURN REQUEST (Safe v_bill handling)
--------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.approve_supplier_return(
    p_business_id UUID,
    p_return_id UUID,
    p_action TEXT, -- 'approved_for_return' or 'rejected'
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
    v_bill RECORD;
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
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_action IS NULL OR lower(btrim(p_action)) NOT IN ('approved_for_return', 'rejected') THEN
        RAISE EXCEPTION 'Invalid action. Must be "approved_for_return" or "rejected".';
    END IF;

    IF lower(btrim(p_action)) = 'rejected' THEN
        IF p_rejection_reason IS NULL OR btrim(p_rejection_reason) = '' THEN
            RAISE EXCEPTION 'A valid non-empty rejection reason is required when rejecting a return request.';
        END IF;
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

    -- Consistent Lock Order Step 1: Lock supplier return row FIRST FOR UPDATE
    SELECT * INTO v_ret FROM public.supplier_returns
    WHERE id = p_return_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier return request not found.';
    END IF;

    IF v_ret.status <> 'pending' THEN
        RAISE EXCEPTION 'Supplier return request has already been processed (status: %).', v_ret.status;
    END IF;

    -- Consistent Lock Order Step 2: Lock purchase bill FOR UPDATE BEFORE supplier selection if linked
    IF v_ret.purchase_bill_id IS NOT NULL THEN
        SELECT * INTO v_bill
        FROM public.purchase_bills
        WHERE id = v_ret.purchase_bill_id AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Purchase bill not found or belongs to another business.';
        END IF;
    END IF;

    -- Enforce strict supplier authority safely avoiding unassigned record access when purchase_bill_id IS NULL
    v_final_supplier := v_ret.supplier_name;
    IF v_ret.purchase_bill_id IS NOT NULL THEN
        IF v_bill.supplier_name IS NOT NULL AND btrim(v_bill.supplier_name) <> '' THEN
            v_final_supplier := btrim(v_bill.supplier_name);
        END IF;
    ELSIF p_supplier_name IS NOT NULL AND btrim(p_supplier_name) <> '' THEN
        v_final_supplier := btrim(p_supplier_name);
    END IF;

    IF v_final_supplier IS NOT NULL AND btrim(v_final_supplier) <> '' AND v_final_supplier <> 'Unassigned Vendor' THEN
        INSERT INTO public.suppliers (business_id, name)
        VALUES (p_business_id, v_final_supplier)
        ON CONFLICT DO NOTHING;
    END IF;

    IF lower(btrim(p_action)) = 'approved_for_return' THEN
        v_app_qty := ROUND(COALESCE(p_approved_quantity, v_ret.quantity), 3);
        IF v_app_qty <= 0 THEN
            RAISE EXCEPTION 'Approved quantity must be greater than zero.';
        END IF;
        IF v_app_qty > v_ret.quantity THEN
            RAISE EXCEPTION 'Approved quantity (%) cannot exceed requested quantity (%).', v_app_qty, v_ret.quantity;
        END IF;

        -- Consistent Lock Order Step 3: Lock product row FOR UPDATE
        SELECT stock_quantity INTO v_current_stock
        FROM public.products
        WHERE id = v_ret.product_id AND business_id = p_business_id
        FOR UPDATE;

        IF v_current_stock IS NULL THEN
            RAISE EXCEPTION 'Product not found in the selected business.';
        END IF;

        -- Consistent Lock Order Step 4: If batch return, lock batch row FOR UPDATE and revalidate stock excluding own pending hold
        IF v_ret.batch_id IS NOT NULL THEN
            SELECT * INTO v_batch FROM public.product_batches
            WHERE id = v_ret.batch_id AND product_id = v_ret.product_id AND business_id = p_business_id
            FOR UPDATE;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'Associated product batch was not found.';
            END IF;

            v_batch_held := GREATEST(0.000, public.get_batch_active_return_holds(p_business_id, v_ret.batch_id) - v_ret.quantity);
            IF v_app_qty > (v_batch.remaining_quantity - v_batch_held) THEN
                RAISE EXCEPTION 'Approved quantity (%) exceeds available unreserved batch stock (%).', v_app_qty, (v_batch.remaining_quantity - v_batch_held);
            END IF;
        ELSE
            -- Unbatched stock revalidation excluding own pending hold
            SELECT COALESCE(SUM(remaining_quantity), 0) INTO v_total_batch_qty
            FROM public.product_batches
            WHERE product_id = v_ret.product_id AND business_id = p_business_id;

            v_unbatched_stock := GREATEST(0, v_current_stock - v_total_batch_qty);

            SELECT COALESCE(SUM(
                CASE
                    WHEN status = 'pending' THEN quantity
                    WHEN status = 'approved_for_return' THEN GREATEST(0.000, COALESCE(approved_quantity, quantity) - COALESCE(total_handed_over_quantity, 0.000))
                    ELSE 0.000
                END
            ), 0.000) INTO v_unbatched_active_holds
            FROM public.supplier_returns
            WHERE business_id = p_business_id
              AND product_id = v_ret.product_id
              AND batch_id IS NULL
              AND status IN ('pending', 'approved_for_return')
              AND id <> p_return_id;

            IF v_app_qty > (v_unbatched_stock - v_unbatched_active_holds) THEN
                RAISE EXCEPTION 'Approved quantity (%) exceeds available unbatched stock (%).', v_app_qty, (v_unbatched_stock - v_unbatched_active_holds);
            END IF;
        END IF;

        -- Purchase bill item validation against locked bill items (only when purchase_bill_id IS NOT NULL and v_bill is assigned)
        IF v_ret.purchase_bill_id IS NOT NULL THEN
            IF v_bill.items IS NOT NULL AND jsonb_typeof(v_bill.items) = 'array' THEN
                FOR v_item IN SELECT value FROM jsonb_array_elements(v_bill.items)
                LOOP
                    IF (v_item.value->>'product_id')::UUID = v_ret.product_id THEN
                        v_line_qty := v_line_qty + COALESCE((v_item.value->>'quantity')::NUMERIC, 0);
                    END IF;
                END LOOP;

                IF v_line_qty > 0 THEN
                    SELECT COALESCE(SUM(COALESCE(approved_quantity, quantity)), 0) INTO v_already_committed
                    FROM public.supplier_returns
                    WHERE purchase_bill_id = v_ret.purchase_bill_id
                      AND product_id = v_ret.product_id
                      AND id <> p_return_id
                      AND status IN ('pending', 'approved_for_return', 'confirmed', 'returned_to_vendor');

                    IF (v_already_committed + v_app_qty) > v_line_qty THEN
                        RAISE EXCEPTION 'Over-return prevention: Total approved return commitments (%) exceed original bill purchased quantity (%).', (v_already_committed + v_app_qty), v_line_qty;
                    END IF;
                END IF;
            END IF;
        END IF;
    ELSE
        v_app_qty := 0.000;
    END IF;

    UPDATE public.supplier_returns
    SET status = lower(btrim(p_action)),
        supplier_name = v_final_supplier,
        original_requested_quantity = COALESCE(original_requested_quantity, quantity),
        approved_quantity = CASE WHEN lower(btrim(p_action)) = 'approved_for_return' THEN v_app_qty ELSE 0.000 END,
        notes = CASE
            WHEN lower(btrim(p_action)) = 'rejected' AND p_rejection_reason IS NOT NULL AND btrim(p_rejection_reason) <> ''
            THEN CONCAT(COALESCE(notes, ''), ' [Rejection reason: ', btrim(p_rejection_reason), ']')
            ELSE notes
        END,
        reviewed_by = v_uid,
        reviewed_at = NOW(),
        updated_at = NOW()
    WHERE id = p_return_id AND business_id = p_business_id;

    RETURN jsonb_build_object(
        'success', true,
        'return_id', p_return_id,
        'status', lower(btrim(p_action)),
        'approved_quantity', v_app_qty,
        'supplier_name', v_final_supplier
    );
END;
$$;

REVOKE ALL ON FUNCTION public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC, TEXT, TEXT) TO authenticated, service_role;

COMMIT;
