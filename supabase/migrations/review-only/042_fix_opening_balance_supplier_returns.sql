-- REVIEW-ONLY MIGRATION 042: FIX OPENING-BALANCE & UNBATCHED SUPPLIER RETURNS (PURCHASE BILL NEVER MANDATORY)
-- Description: Updates submit_supplier_return RPC to ensure a purchase bill is NEVER mandatory for supplier returns.
-- Applies to opening-balance stock, manually added stock, purchase-received stock with or without bills, and unbatched stock
-- (including unbatched remainders on expiry-tracked products).
-- Corrects INSERT columns to match actual production supplier_returns schema (including NOT NULL supplier_name and requested_by).
-- NOTE: Review-only script. Do not execute against production database without explicit approval.

CREATE OR REPLACE FUNCTION public.submit_supplier_return(
    p_business_id UUID,
    p_purchase_bill_id UUID DEFAULT NULL,
    p_product_id UUID DEFAULT NULL,
    p_batch_id UUID DEFAULT NULL,
    p_quantity NUMERIC DEFAULT 0,
    p_reason TEXT DEFAULT 'damaged',
    p_notes TEXT DEFAULT NULL,
    p_evidence_url TEXT DEFAULT NULL,
    p_supplier_name TEXT DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_return_id UUID;
    v_norm_qty NUMERIC(12,3);
    v_track_expiry BOOLEAN;
    v_physical_stock NUMERIC;
    v_active_holds NUMERIC;
    v_batch RECORD;
    v_batch_held NUMERIC;
    v_total_batch_qty NUMERIC := 0;
    v_unbatched_stock NUMERIC := 0;
    v_effective_purchase_bill_id UUID := NULL;
    v_bill RECORD;
    v_authoritative_supplier TEXT := 'Unassigned Vendor';
    v_authoritative_ref TEXT := NULL;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_product_id IS NULL THEN
        RAISE EXCEPTION 'Product ID is required for supplier return.';
    END IF;

    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Return quantity must be greater than zero.';
    END IF;

    v_norm_qty := ROUND(p_quantity, 3);
    IF v_norm_qty <= 0 THEN
        RAISE EXCEPTION 'Return quantity must be greater than zero after 3-decimal precision normalization.';
    END IF;

    -- Verify active business membership
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_uid
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
    ) THEN
        RAISE EXCEPTION 'Access denied: You are not authorized to submit supplier returns for this business.';
    END IF;

    -- Lock product row FOR UPDATE
    SELECT stock_quantity, track_expiry INTO v_physical_stock, v_track_expiry
    FROM public.products
    WHERE id = p_product_id AND business_id = p_business_id
    FOR UPDATE;

    IF v_physical_stock IS NULL THEN
        RAISE EXCEPTION 'Product not found in the selected business.';
    END IF;

    v_active_holds := public.get_product_active_return_holds(p_business_id, p_product_id);
    IF v_norm_qty > (v_physical_stock - v_active_holds) THEN
        RAISE EXCEPTION 'Cannot reserve return quantity (%): exceeds available stock (% physical, % already on hold).', v_norm_qty, v_physical_stock, v_active_holds;
    END IF;

    -- Check unbatched stock availability if p_batch_id IS NULL for expiry-tracked products
    SELECT COALESCE(SUM(remaining_quantity), 0) INTO v_total_batch_qty
    FROM public.product_batches
    WHERE product_id = p_product_id AND business_id = p_business_id;

    v_unbatched_stock := GREATEST(0, v_physical_stock - v_total_batch_qty);

    IF COALESCE(v_track_expiry, false) AND p_batch_id IS NULL THEN
        IF v_norm_qty > v_unbatched_stock THEN
            RAISE EXCEPTION 'Batch ID is mandatory for expiry-tracked products unless returning available unbatched stock (available unbatched: %).', v_unbatched_stock;
        END IF;
    END IF;

    -- If batch_id provided, lock batch row FOR UPDATE and verify remaining unreserved quantity
    IF p_batch_id IS NOT NULL THEN
        SELECT * INTO v_batch FROM public.product_batches
        WHERE id = p_batch_id AND product_id = p_product_id AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Specified batch does not belong to this product and business.';
        END IF;

        -- Purchase bill is never mandatory: retain batch's purchase_bill_id as optional reference if present, else NULL
        v_effective_purchase_bill_id := v_batch.purchase_bill_id;

        v_batch_held := public.get_batch_active_return_holds(p_business_id, p_batch_id);
        IF v_norm_qty > (v_batch.remaining_quantity - v_batch_held) THEN
            RAISE EXCEPTION 'Cannot reserve batch return quantity (%): exceeds available unreserved batch stock (% remaining, % already on hold).', v_norm_qty, v_batch.remaining_quantity, v_batch_held;
        END IF;
    ELSE
        -- Unbatched return: purchase bill is optional (can be NULL, or passed explicitly)
        v_effective_purchase_bill_id := p_purchase_bill_id;
    END IF;

    -- Populate supplier name and purchase bill reference authoritatively if purchase_bill_id is provided
    IF v_effective_purchase_bill_id IS NOT NULL THEN
        SELECT * INTO v_bill FROM public.purchase_bills
        WHERE id = v_effective_purchase_bill_id AND business_id = p_business_id;

        IF FOUND THEN
            v_authoritative_supplier := COALESCE(v_bill.supplier_name, 'Unknown Vendor');
            v_authoritative_ref := v_bill.invoice_no;
        END IF;
    END IF;

    -- If supplier name provided explicitly or via parameter override, use it if authoritative is default
    IF p_supplier_name IS NOT NULL AND btrim(p_supplier_name) <> '' THEN
        v_authoritative_supplier := btrim(p_supplier_name);
    END IF;

    -- Insert pending supplier return request (Status: pending, no stock deduction) matching exact schema columns
    INSERT INTO public.supplier_returns (
        business_id, purchase_bill_id, purchase_bill_reference, supplier_name,
        product_id, batch_id, quantity, reason, notes, evidence_url, status, requested_by
    ) VALUES (
        p_business_id, v_effective_purchase_bill_id, v_authoritative_ref, v_authoritative_supplier,
        p_product_id, p_batch_id, v_norm_qty, lower(btrim(p_reason)),
        NULLIF(btrim(p_notes), ''), NULLIF(btrim(p_evidence_url), ''), 'pending', v_uid
    ) RETURNING id INTO v_return_id;

    RETURN jsonb_build_object(
        'success', true,
        'return_id', v_return_id,
        'status', 'pending',
        'purchase_bill_id', v_effective_purchase_bill_id,
        'supplier_name', v_authoritative_supplier
    );
END;
$$;

REVOKE ALL ON FUNCTION public.submit_supplier_return(UUID, UUID, UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_supplier_return(UUID, UUID, UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, TEXT) TO authenticated, service_role;
