-- ============================================================================
-- FORWARD-ONLY REVIEW MIGRATION 059: SUPPLIER RETURN SUBMISSION IDEMPOTENCY MASTER
-- Target Production Project: bagufluurqjjelrvhjqu (After Migration 050)
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITH EXPLICIT APPROVAL.
-- ============================================================================

BEGIN;

-- 1. ADD IDEMPOTENCY COLUMNS TO SUPPLIER_RETURNS IF NOT EXISTS
ALTER TABLE IF EXISTS public.supplier_returns
ADD COLUMN IF NOT EXISTS idempotency_key UUID NULL,
ADD COLUMN IF NOT EXISTS payload_hash TEXT NULL;

-- 2. PRE-CHECK FOR EXISTING DUPLICATE IDEMPOTENCY KEYS (HALTS MIGRATION ON CONFLICT)
DO $$
DECLARE
    v_dup_count INT;
BEGIN
    SELECT COUNT(*) INTO v_dup_count
    FROM (
        SELECT business_id, idempotency_key
        FROM public.supplier_returns
        WHERE idempotency_key IS NOT NULL
        GROUP BY business_id, idempotency_key
        HAVING COUNT(*) > 1
    ) dups;

    IF v_dup_count > 0 THEN
        RAISE EXCEPTION 'MIGRATION HALTED: Found % duplicate (business_id, idempotency_key) groups in public.supplier_returns. Resolve duplicate records before applying unique index.', v_dup_count;
    END IF;
END;
$$;

-- 3. UNIQUE PARTIAL INDEX ON (business_id, idempotency_key)
CREATE UNIQUE INDEX IF NOT EXISTS idx_supplier_returns_idempotency
ON public.supplier_returns (business_id, idempotency_key)
WHERE idempotency_key IS NOT NULL;

-- 4. SAFE DROP OF VERIFIED PRODUCTION 9-ARGUMENT OVERLOAD ONLY
DROP FUNCTION IF EXISTS public.submit_supplier_return(UUID, UUID, UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, TEXT);

--------------------------------------------------------------------------------
-- RPC: SUBMIT SUPPLIER RETURN WITH CANONICAL PRE-RESOLVED HASHING & IDEMPOTENCY
--------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.submit_supplier_return(
    p_business_id UUID,
    p_purchase_bill_id UUID DEFAULT NULL,
    p_product_id UUID DEFAULT NULL,
    p_batch_id UUID DEFAULT NULL,
    p_quantity NUMERIC DEFAULT 0,
    p_reason TEXT DEFAULT 'damaged',
    p_notes TEXT DEFAULT NULL,
    p_evidence_url TEXT DEFAULT NULL,
    p_supplier_name TEXT DEFAULT NULL,
    p_idempotency_key UUID DEFAULT NULL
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
    v_unbatched_active_holds NUMERIC := 0;
    v_effective_purchase_bill_id UUID := NULL;
    v_bill public.purchase_bills%ROWTYPE;
    v_has_bill BOOLEAN := FALSE;
    v_authoritative_supplier TEXT := 'Unassigned Vendor';
    v_authoritative_ref TEXT := NULL;
    v_pre_batch_bill_id UUID := NULL;
    v_payload_json JSONB;
    v_payload_hash TEXT;
    v_existing RECORD;
BEGIN
    IF v_uid IS NULL THEN RAISE EXCEPTION 'Authentication required.'; END IF;
    IF p_product_id IS NULL THEN RAISE EXCEPTION 'Product ID is required for supplier return.'; END IF;
    IF p_quantity IS NULL OR p_quantity <= 0 THEN RAISE EXCEPTION 'Return quantity must be greater than zero.'; END IF;

    v_norm_qty := ROUND(p_quantity, 3);
    IF v_norm_qty <= 0 THEN RAISE EXCEPTION 'Return quantity must be greater than zero after 3-decimal precision normalization.'; END IF;

    -- Verify active business membership
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id AND bm.user_id = v_uid AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
    ) THEN
        RAISE EXCEPTION 'Access denied: You are not authorized to submit supplier returns for this business.';
    END IF;

    -- Pre-resolve batch purchase bill reference if batch supplied
    IF p_batch_id IS NOT NULL THEN
        SELECT purchase_bill_id INTO v_pre_batch_bill_id
        FROM public.product_batches
        WHERE id = p_batch_id AND product_id = p_product_id AND business_id = p_business_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Specified batch does not belong to this product and business.';
        END IF;

        IF v_pre_batch_bill_id IS NULL AND p_purchase_bill_id IS NOT NULL THEN
            RAISE EXCEPTION 'Opening-stock batch cannot be linked to a purchase bill.';
        END IF;
    END IF;

    -- Pre-resolve effective purchase bill ID and authoritative supplier BEFORE payload hash calculation
    IF p_purchase_bill_id IS NOT NULL THEN
        IF v_pre_batch_bill_id IS NOT NULL AND v_pre_batch_bill_id <> p_purchase_bill_id THEN
            RAISE EXCEPTION 'Specified batch was not received from purchase bill %; submission rejected.', p_purchase_bill_id;
        END IF;

        SELECT * INTO v_bill FROM public.purchase_bills WHERE id = p_purchase_bill_id AND business_id = p_business_id FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Supplied purchase bill does not belong to this business.';
        END IF;
        v_has_bill := TRUE;
        v_effective_purchase_bill_id := p_purchase_bill_id;
        IF v_bill.supplier_name IS NOT NULL AND btrim(v_bill.supplier_name) <> '' THEN
            v_authoritative_supplier := btrim(v_bill.supplier_name);
        END IF;
        v_authoritative_ref := v_bill.invoice_no;
    ELSIF v_pre_batch_bill_id IS NOT NULL THEN
        SELECT * INTO v_bill FROM public.purchase_bills WHERE id = v_pre_batch_bill_id AND business_id = p_business_id FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Batch purchase bill does not belong to this business.';
        END IF;
        v_has_bill := TRUE;
        v_effective_purchase_bill_id := v_pre_batch_bill_id;
        IF v_bill.supplier_name IS NOT NULL AND btrim(v_bill.supplier_name) <> '' THEN
            v_authoritative_supplier := btrim(v_bill.supplier_name);
        END IF;
        v_authoritative_ref := v_bill.invoice_no;
    END IF;

    IF (v_effective_purchase_bill_id IS NULL OR v_authoritative_supplier = 'Unassigned Vendor') AND p_supplier_name IS NOT NULL AND btrim(p_supplier_name) <> '' THEN
        v_authoritative_supplier := btrim(p_supplier_name);
    END IF;

    -- Stable canonical normalized payload hash including pre-resolved effective values
    v_payload_json := jsonb_build_object(
        'purchase_bill_id', v_effective_purchase_bill_id,
        'product_id', p_product_id,
        'batch_id', p_batch_id,
        'quantity', v_norm_qty,
        'reason', lower(btrim(p_reason)),
        'notes', NULLIF(btrim(COALESCE(p_notes, '')), ''),
        'evidence_url', NULLIF(btrim(COALESCE(p_evidence_url, '')), ''),
        'supplier_name', btrim(v_authoritative_supplier)
    );
    v_payload_hash := md5(v_payload_json::TEXT);

    -- 64-bit hashtextextended transaction advisory lock with seed 0 to reduce hash collision probability across businesses/keys
    IF p_idempotency_key IS NOT NULL THEN
        PERFORM pg_advisory_xact_lock(hashtextextended(p_business_id::TEXT || p_idempotency_key::TEXT, 0));

        -- Phase 1: Initial Idempotency Lookup (Before acquiring product row lock)
        SELECT id, status, payload_hash INTO v_existing
        FROM public.supplier_returns
        WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

        IF FOUND THEN
            IF v_existing.payload_hash IS DISTINCT FROM v_payload_hash THEN
                RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different submission payload.';
            END IF;
            RETURN jsonb_build_object('success', true, 'return_id', v_existing.id, 'status', v_existing.status, 'duplicate_prevented', true);
        END IF;
    END IF;

    -- Lock product row FOR UPDATE
    SELECT stock_quantity, track_expiry INTO v_physical_stock, v_track_expiry
    FROM public.products WHERE id = p_product_id AND business_id = p_business_id FOR UPDATE;

    IF v_physical_stock IS NULL THEN
        RAISE EXCEPTION 'Product not found in the selected business.';
    END IF;

    -- Phase 2: Second Idempotency Lookup (After acquiring product row lock, before hold calculations)
    IF p_idempotency_key IS NOT NULL THEN
        SELECT id, status, payload_hash INTO v_existing
        FROM public.supplier_returns
        WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

        IF FOUND THEN
            IF v_existing.payload_hash IS DISTINCT FROM v_payload_hash THEN
                RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different submission payload.';
            END IF;
            RETURN jsonb_build_object('success', true, 'return_id', v_existing.id, 'status', v_existing.status, 'duplicate_prevented', true);
        END IF;
    END IF;

    -- Calculate active holds and validate stock availability
    v_active_holds := public.get_product_active_return_holds(p_business_id, p_product_id);
    IF v_norm_qty > (v_physical_stock - v_active_holds) THEN
        RAISE EXCEPTION 'Cannot reserve return quantity (%): exceeds available stock (% physical, % already on hold).', v_norm_qty, v_physical_stock, v_active_holds;
    END IF;

    SELECT COALESCE(SUM(remaining_quantity), 0) INTO v_total_batch_qty FROM public.product_batches WHERE product_id = p_product_id AND business_id = p_business_id;
    v_unbatched_stock := GREATEST(0, v_physical_stock - v_total_batch_qty);

    SELECT COALESCE(SUM(
        CASE
            WHEN status = 'pending' THEN quantity
            WHEN status = 'approved_for_return' THEN GREATEST(0.000, COALESCE(approved_quantity, quantity) - COALESCE(total_handed_over_quantity, 0.000))
            ELSE 0.000
        END
    ), 0.000) INTO v_unbatched_active_holds
    FROM public.supplier_returns
    WHERE business_id = p_business_id AND product_id = p_product_id AND batch_id IS NULL AND status IN ('pending', 'approved_for_return');

    IF p_batch_id IS NOT NULL THEN
        SELECT * INTO v_batch FROM public.product_batches WHERE id = p_batch_id AND product_id = p_product_id AND business_id = p_business_id FOR UPDATE;
        IF NOT FOUND THEN
            RAISE EXCEPTION 'Specified batch does not belong to this product and business.';
        END IF;

        -- Revalidate batch purchase bill reference concurrently
        IF v_batch.purchase_bill_id IS DISTINCT FROM v_pre_batch_bill_id THEN
            RAISE EXCEPTION 'Batch purchase bill reference changed concurrently; revalidation failed.';
        END IF;

        v_batch_held := public.get_batch_active_return_holds(p_business_id, p_batch_id);
        IF v_norm_qty > (v_batch.remaining_quantity - v_batch_held) THEN
            RAISE EXCEPTION 'Cannot reserve batch return quantity (%): exceeds available unreserved batch stock (% remaining, % already on hold).', v_norm_qty, v_batch.remaining_quantity, v_batch_held;
        END IF;
    ELSE
        IF v_norm_qty > (v_unbatched_stock - v_unbatched_active_holds) THEN
            RAISE EXCEPTION 'Cannot reserve unbatched return quantity (%): exceeds available unbatched stock (% unbatched, % already on unbatched hold).', v_norm_qty, v_unbatched_stock, v_unbatched_active_holds;
        END IF;
    END IF;

    -- Insert return request with robust unique_violation handling restricted strictly to idx_supplier_returns_idempotency
    BEGIN
        INSERT INTO public.supplier_returns (
            business_id, purchase_bill_id, purchase_bill_reference, supplier_name,
            product_id, batch_id, quantity, reason, notes, evidence_url, status, requested_by,
            idempotency_key, payload_hash
        ) VALUES (
            p_business_id, v_effective_purchase_bill_id, v_authoritative_ref, v_authoritative_supplier,
            p_product_id, p_batch_id, v_norm_qty, lower(btrim(p_reason)),
            NULLIF(btrim(p_notes), ''), NULLIF(btrim(p_evidence_url), ''), 'pending', v_uid,
            p_idempotency_key, v_payload_hash
        ) RETURNING id INTO v_return_id;
    EXCEPTION WHEN unique_violation THEN
        DECLARE
            v_constraint_name TEXT;
        BEGIN
            GET STACKED DIAGNOSTICS v_constraint_name = CONSTRAINT_NAME;
            IF v_constraint_name = 'idx_supplier_returns_idempotency' THEN
                SELECT id, status, payload_hash INTO v_existing
                FROM public.supplier_returns
                WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

                IF FOUND THEN
                    IF v_existing.payload_hash IS DISTINCT FROM v_payload_hash THEN
                        RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different submission payload.';
                    END IF;
                    RETURN jsonb_build_object('success', true, 'return_id', v_existing.id, 'status', v_existing.status, 'duplicate_prevented', true);
                END IF;
            END IF;
            RAISE;
        END;
    END;

    RETURN jsonb_build_object('success', true, 'return_id', v_return_id, 'status', 'pending', 'purchase_bill_id', v_effective_purchase_bill_id, 'supplier_name', v_authoritative_supplier);
END;
$$;

-- Ensure function ownership is explicitly assigned to postgres superuser matching production verification findings
ALTER FUNCTION public.submit_supplier_return(UUID, UUID, UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, TEXT, UUID) OWNER TO postgres;

REVOKE ALL ON FUNCTION public.submit_supplier_return(UUID, UUID, UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.submit_supplier_return(UUID, UUID, UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, TEXT, UUID) TO authenticated, postgres, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
