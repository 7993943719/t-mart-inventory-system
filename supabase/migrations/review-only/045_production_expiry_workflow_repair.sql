-- ============================================================================
-- FORWARD-ONLY PRODUCTION MIGRATION 045: EXPIRY & SUPPLIER RETURN REPAIR
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT EXPLICIT APPROVAL.
-- ============================================================================

BEGIN;

-- 1. SAFE DROP OF OBSOLETE FUNCTION OVERLOADS TO PREVENT POSTGREST AMBIGUITY
DROP FUNCTION IF EXISTS public.submit_supplier_return(UUID, UUID, UUID, UUID, NUMERIC, TEXT, TEXT, TEXT);
DROP FUNCTION IF EXISTS public.submit_supplier_return(UUID, UUID, UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, TEXT);

DROP FUNCTION IF EXISTS public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC);
DROP FUNCTION IF EXISTS public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC, TEXT);
DROP FUNCTION IF EXISTS public.approve_supplier_return(UUID, UUID, TEXT, NUMERIC, TEXT, TEXT);

DROP FUNCTION IF EXISTS public.record_physical_return(UUID, UUID, DATE, TEXT, TEXT, NUMERIC, UUID);
DROP FUNCTION IF EXISTS public.record_damage_disposal(UUID, UUID, UUID, NUMERIC, TEXT, NUMERIC, TEXT, TEXT, UUID);
DROP FUNCTION IF EXISTS public.record_supplier_return_partial_payment(UUID, UUID, NUMERIC, TEXT, DATE, TEXT, TEXT, UUID);
DROP FUNCTION IF EXISTS public.delete_supplier_return(UUID, UUID, TEXT);


--------------------------------------------------------------------------------
-- 2. LEAST-PRIVILEGE ROLE HARDENING: tweb_batch_mutator
--------------------------------------------------------------------------------
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'tweb_batch_mutator') THEN
        CREATE ROLE tweb_batch_mutator NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT;
    ELSE
        ALTER ROLE tweb_batch_mutator NOLOGIN NOSUPERUSER NOCREATEDB NOCREATEROLE NOINHERIT;
    END IF;
END
$$;

-- Security Justification for BYPASSRLS:
-- tweb_batch_mutator is a dedicated non-login role executing inventory mutation RPCs as SECURITY DEFINER.
-- Because existing table RLS policies rely on active Supabase Auth session checks (e.g. auth.uid()),
-- and backend execution lacks an active JWT context, granting BYPASSRLS is required so authorized RPCs
-- can successfully perform inventory writes while application-level business authorization checks remain fully enforced.
ALTER ROLE tweb_batch_mutator BYPASSRLS;

-- Temporarily grant CREATE on schema public for function ownership transfer
GRANT USAGE, CREATE ON SCHEMA public TO tweb_batch_mutator;

-- Grant exact least-privilege table access required by tweb_batch_mutator functions
GRANT SELECT ON public.businesses TO tweb_batch_mutator;
GRANT SELECT ON public.business_members TO tweb_batch_mutator;
GRANT SELECT, UPDATE ON public.supplier_returns TO tweb_batch_mutator;
GRANT SELECT ON public.purchase_bills TO tweb_batch_mutator;
GRANT SELECT, UPDATE ON public.products TO tweb_batch_mutator;
GRANT SELECT, UPDATE ON public.product_batches TO tweb_batch_mutator;
GRANT SELECT, INSERT ON public.supplier_return_handovers TO tweb_batch_mutator;
GRANT SELECT, INSERT ON public.stock_movements TO tweb_batch_mutator;
GRANT SELECT, INSERT ON public.stock_disposals TO tweb_batch_mutator;
GRANT SELECT, INSERT ON public.suppliers TO tweb_batch_mutator;
GRANT SELECT, INSERT ON public.supplier_return_payments TO tweb_batch_mutator;

-- Grant EXECUTE on required helper functions to tweb_batch_mutator
GRANT EXECUTE ON FUNCTION public.get_batch_active_return_holds(UUID, UUID) TO tweb_batch_mutator;
GRANT EXECUTE ON FUNCTION public.get_product_active_return_holds(UUID, UUID) TO tweb_batch_mutator;


--------------------------------------------------------------------------------
-- 3. SCHEMA COMPATIBILITY: PERSISTENT ARCHIVE STATUS & CURRENT_USER EXPIRY GUARD
--------------------------------------------------------------------------------
-- Safely update supplier_returns status constraint to include 'archived' for persistent distinguishability
ALTER TABLE public.supplier_returns DROP CONSTRAINT IF EXISTS supplier_returns_status_check;
ALTER TABLE public.supplier_returns ADD CONSTRAINT supplier_returns_status_check
    CHECK (status IN ('pending', 'approved_for_return', 'confirmed', 'rejected', 'returned_to_vendor', 'archived'));

-- Ensure payload_hash column exists on stock_disposals, supplier_return_handovers, supplier_return_payments
ALTER TABLE IF EXISTS public.stock_disposals ADD COLUMN IF NOT EXISTS payload_hash TEXT NULL;
ALTER TABLE IF EXISTS public.supplier_return_handovers ADD COLUMN IF NOT EXISTS payload_hash TEXT NULL;
ALTER TABLE IF EXISTS public.supplier_return_payments ADD COLUMN IF NOT EXISTS payload_hash TEXT NULL;

-- Secure Expiry Tracked Stock Movement Guard Function & Trigger (Identity-Based Security)
-- Fails closed if tracking state cannot be determined or if current_user is not tweb_batch_mutator during mutation
CREATE OR REPLACE FUNCTION public.guard_expiry_tracked_stock_movement()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $$
DECLARE
  v_old_business_id uuid;
  v_old_product_id uuid;
  v_new_business_id uuid;
  v_new_product_id uuid;
  v_old_tracked boolean;
  v_new_tracked boolean;
  v_current_user text;
BEGIN
  v_current_user := current_user;

  IF TG_OP = 'DELETE' OR TG_OP = 'UPDATE' THEN
    v_old_business_id := OLD.business_id;
    v_old_product_id := OLD.product_id;

    SELECT p.track_expiry INTO v_old_tracked
    FROM public.products AS p
    WHERE p.id = v_old_product_id AND p.business_id = v_old_business_id;

    IF v_old_tracked IS NULL THEN
      RAISE EXCEPTION 'Security error: Unable to determine expiry tracking state for old product % in business %.', v_old_product_id, v_old_business_id;
    END IF;

    IF COALESCE(v_old_tracked, false) AND v_current_user <> 'tweb_batch_mutator' THEN
      RAISE EXCEPTION 'Direct stock movement modifications are blocked for expiry-tracked products. Use the approved batch-aware workflow.';
    END IF;
  END IF;

  IF TG_OP = 'INSERT' OR TG_OP = 'UPDATE' THEN
    v_new_business_id := NEW.business_id;
    v_new_product_id := NEW.product_id;

    SELECT p.track_expiry INTO v_new_tracked
    FROM public.products AS p
    WHERE p.id = v_new_product_id AND p.business_id = v_new_business_id;

    IF v_new_tracked IS NULL THEN
      RAISE EXCEPTION 'Security error: Unable to determine expiry tracking state for new product % in business %.', v_new_product_id, v_new_business_id;
    END IF;

    IF COALESCE(v_new_tracked, false) AND v_current_user <> 'tweb_batch_mutator' THEN
      RAISE EXCEPTION 'Direct stock movement writes are blocked for expiry-tracked products. Use the approved batch-aware workflow.';
    END IF;
  END IF;

  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS stock_movements_expiry_batch_guard ON public.stock_movements;
CREATE TRIGGER stock_movements_expiry_batch_guard
BEFORE INSERT OR UPDATE OR DELETE ON public.stock_movements
FOR EACH ROW EXECUTE FUNCTION public.guard_expiry_tracked_stock_movement();


--------------------------------------------------------------------------------
-- 4. RPC: SUBMIT SUPPLIER RETURN REQUEST (9 Parameters, requested_by Column)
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
    v_unbatched_active_holds NUMERIC := 0;
    v_effective_purchase_bill_id UUID := NULL;
    v_bill RECORD;
    v_authoritative_supplier TEXT := 'Unassigned Vendor';
    v_authoritative_ref TEXT := NULL;
    v_pre_batch_bill_id UUID := NULL;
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

    -- Step 1: Initial non-locking batch reference read if p_batch_id provided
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

    -- Step 2: Acquire Purchase Bill Lock FOR UPDATE FIRST (Lock Order: purchase_bills -> products -> product_batches)
    IF p_purchase_bill_id IS NOT NULL THEN
        IF v_pre_batch_bill_id IS NOT NULL AND v_pre_batch_bill_id <> p_purchase_bill_id THEN
            RAISE EXCEPTION 'Specified batch was not received from purchase bill %; submission rejected.', p_purchase_bill_id;
        END IF;

        SELECT * INTO v_bill FROM public.purchase_bills
        WHERE id = p_purchase_bill_id AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Supplied purchase bill does not belong to this business.';
        END IF;
        v_effective_purchase_bill_id := p_purchase_bill_id;
        IF v_bill.supplier_name IS NOT NULL AND btrim(v_bill.supplier_name) <> '' THEN
            v_authoritative_supplier := btrim(v_bill.supplier_name);
        END IF;
        v_authoritative_ref := v_bill.invoice_no;
    ELSIF v_pre_batch_bill_id IS NOT NULL THEN
        SELECT * INTO v_bill FROM public.purchase_bills
        WHERE id = v_pre_batch_bill_id AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Batch purchase bill does not belong to this business.';
        END IF;
        v_effective_purchase_bill_id := v_pre_batch_bill_id;
        IF v_bill.supplier_name IS NOT NULL AND btrim(v_bill.supplier_name) <> '' THEN
            v_authoritative_supplier := btrim(v_bill.supplier_name);
        END IF;
        v_authoritative_ref := v_bill.invoice_no;
    END IF;

    -- Step 3: Lock product row FOR UPDATE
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

    -- Calculate available unbatched stock for this product
    SELECT COALESCE(SUM(remaining_quantity), 0) INTO v_total_batch_qty
    FROM public.product_batches
    WHERE product_id = p_product_id AND business_id = p_business_id;

    v_unbatched_stock := GREATEST(0, v_physical_stock - v_total_batch_qty);

    -- Calculate active unbatched return holds
    SELECT COALESCE(SUM(
        CASE
            WHEN status = 'pending' THEN quantity
            WHEN status = 'approved_for_return' THEN GREATEST(0.000, COALESCE(approved_quantity, quantity) - COALESCE(total_handed_over_quantity, 0.000))
            ELSE 0.000
        END
    ), 0.000) INTO v_unbatched_active_holds
    FROM public.supplier_returns
    WHERE business_id = p_business_id
      AND product_id = p_product_id
      AND batch_id IS NULL
      AND status IN ('pending', 'approved_for_return');

    -- Step 4: Lock and revalidate batch row FOR UPDATE if p_batch_id provided
    IF p_batch_id IS NOT NULL THEN
        SELECT * INTO v_batch FROM public.product_batches
        WHERE id = p_batch_id AND product_id = p_product_id AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Specified batch does not belong to this product and business.';
        END IF;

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

    IF (v_effective_purchase_bill_id IS NULL OR v_authoritative_supplier = 'Unassigned Vendor') AND p_supplier_name IS NOT NULL AND btrim(p_supplier_name) <> '' THEN
        v_authoritative_supplier := btrim(p_supplier_name);
    END IF;

    -- Step 5: Insert into supplier_returns using correct requested_by column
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


--------------------------------------------------------------------------------
-- 5. RPC: APPROVE OR REJECT SUPPLIER RETURN REQUEST
-- Lock Order: supplier_returns -> purchase_bills -> products -> product_batches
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
    v_bill_supplier TEXT;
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

    -- Enforce strict supplier authority: lock/read bill supplier first before caller override
    v_final_supplier := v_ret.supplier_name;
    IF v_ret.purchase_bill_id IS NOT NULL AND v_bill.supplier_name IS NOT NULL AND btrim(v_bill.supplier_name) <> '' THEN
        v_final_supplier := btrim(v_bill.supplier_name);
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

        -- Purchase bill item validation against locked bill items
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


--------------------------------------------------------------------------------
-- 6. RPC: RECORD PHYSICAL RETURN HANDOVER (Least-Privilege tweb_batch_mutator Execution)
--------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.record_physical_return(
    p_business_id UUID,
    p_return_id UUID,
    p_return_date DATE,
    p_returned_by_person TEXT,
    p_notes TEXT DEFAULT NULL,
    p_returned_quantity NUMERIC DEFAULT NULL,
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
    v_bill RECORD;
    v_current_stock NUMERIC;
    v_track_expiry BOOLEAN;
    v_batch RECORD;
    v_batch_held NUMERIC;
    v_total_batch_qty NUMERIC := 0;
    v_unbatched_stock NUMERIC := 0;
    v_unbatched_active_holds NUMERIC := 0;
    v_updated_rows INT;
    v_handover_qty NUMERIC(12,3);
    v_approved_qty NUMERIC(12,3);
    v_total_handed_over NUMERIC(12,3);
    v_remaining_approved NUMERIC(12,3);
    v_new_status TEXT;
    v_new_handover_id UUID;
    v_payload_json JSONB;
    v_payload_hash TEXT;
    v_existing_handover RECORD;
    v_constraint_name TEXT;
    v_business_today DATE := timezone('Asia/Kolkata', NOW())::date;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'Idempotency key is mandatory for physical vendor return submissions.';
    END IF;

    -- Authorize Owner or Admin ONLY for physical handover
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_uid
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
          AND lower(bm.role) IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can record physical vendor handover.';
    END IF;

    -- Lock supplier_returns row FIRST
    SELECT * INTO v_ret FROM public.supplier_returns
    WHERE id = p_return_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier return request not found.';
    END IF;

    v_approved_qty := COALESCE(v_ret.approved_quantity, v_ret.original_requested_quantity, v_ret.quantity);
    v_total_handed_over := COALESCE(v_ret.total_handed_over_quantity, 0.000);
    v_remaining_approved := GREATEST(0.000, v_approved_qty - v_total_handed_over);

    IF p_returned_quantity IS NULL THEN
        RAISE EXCEPTION 'Handover quantity is required.';
    END IF;

    IF p_returned_quantity <= 0 THEN
        RAISE EXCEPTION 'Handover quantity must be greater than zero.';
    END IF;

    v_handover_qty := ROUND(p_returned_quantity, 3);

    IF v_handover_qty <= 0 THEN
        RAISE EXCEPTION 'Handover quantity must be greater than zero.';
    END IF;

    -- Normalize payload for hashing using exact normalized v_handover_qty
    v_payload_json := jsonb_build_object(
        'return_id', p_return_id,
        'returned_quantity', v_handover_qty,
        'return_date', COALESCE(p_return_date, v_business_today),
        'physical_returned_by', btrim(COALESCE(p_returned_by_person, '')),
        'notes', NULLIF(btrim(COALESCE(p_notes, '')), '')
    );
    v_payload_hash := md5(v_payload_json::TEXT);

    -- Check for existing idempotency key before any inventory mutations
    SELECT * INTO v_existing_handover
    FROM public.supplier_return_handovers
    WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

    IF v_existing_handover.id IS NOT NULL THEN
        IF v_existing_handover.supplier_return_id <> p_return_id THEN
            RAISE EXCEPTION 'Idempotency key collision: this key was already used for a different supplier return.';
        END IF;
        IF v_existing_handover.payload_hash IS DISTINCT FROM v_payload_hash THEN
            RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different handover payload.';
        END IF;

        RETURN jsonb_build_object(
            'success', true,
            'return_id', p_return_id,
            'handover_id', v_existing_handover.id,
            'duplicate_prevented', true
        );
    END IF;

    IF v_handover_qty > v_remaining_approved THEN
        RAISE EXCEPTION 'Handover quantity (%) exceeds remaining approved return quantity (%).', v_handover_qty, v_remaining_approved;
    END IF;

    IF v_ret.status = 'returned_to_vendor' OR v_total_handed_over >= v_approved_qty THEN
        RAISE EXCEPTION 'Return request has already been fully returned to vendor.';
    END IF;

    IF v_ret.status <> 'approved_for_return' THEN
        RAISE EXCEPTION 'Return request must be approved for return before recording physical handover (current status: %).', v_ret.status;
    END IF;

    -- Lock purchase bill FOR UPDATE if present
    IF v_ret.purchase_bill_id IS NOT NULL THEN
        SELECT * INTO v_bill
        FROM public.purchase_bills
        WHERE id = v_ret.purchase_bill_id
          AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Purchase bill not found or belongs to another business.';
        END IF;
    END IF;

    -- Lock product row FOR UPDATE
    SELECT stock_quantity, track_expiry INTO v_current_stock, v_track_expiry
    FROM public.products
    WHERE id = v_ret.product_id AND business_id = p_business_id
    FOR UPDATE;

    IF v_current_stock IS NULL THEN
        RAISE EXCEPTION 'Product not found in the selected business.';
    END IF;

    IF v_handover_qty > v_current_stock THEN
        RAISE EXCEPTION 'Handover quantity (%) exceeds current aggregate product stock (%).', v_handover_qty, v_current_stock;
    END IF;

    -- Record handover entry FIRST before any batch quantity update or stock movement
    BEGIN
        INSERT INTO public.supplier_return_handovers (
            business_id, supplier_return_id, handed_over_quantity, return_date,
            physical_returned_by, notes, idempotency_key, payload_hash, created_by
        ) VALUES (
            p_business_id, p_return_id, v_handover_qty, COALESCE(p_return_date, v_business_today),
            btrim(p_returned_by_person), NULLIF(btrim(p_notes), ''), p_idempotency_key, v_payload_hash, v_uid
        ) RETURNING id INTO v_new_handover_id;
    EXCEPTION WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint_name = constraint_name;
        IF v_constraint_name IN ('idx_supplier_return_handovers_biz_idempotency', 'idx_supplier_return_handovers_idempotency') THEN
            SELECT * INTO v_existing_handover
            FROM public.supplier_return_handovers
            WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

            IF v_existing_handover.id IS NOT NULL
               AND v_existing_handover.supplier_return_id = p_return_id
               AND v_existing_handover.payload_hash IS DISTINCT FROM v_payload_hash THEN
                RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different handover payload.';
            END IF;

            IF v_existing_handover.id IS NOT NULL AND v_existing_handover.supplier_return_id = p_return_id THEN
                RETURN jsonb_build_object(
                    'success', true,
                    'return_id', p_return_id,
                    'handover_id', v_existing_handover.id,
                    'duplicate_prevented', true
                );
            END IF;
        END IF;
        RAISE;
    END;

    -- Mutate batch stock AFTER successful handover insertion
    IF v_ret.batch_id IS NOT NULL THEN
        SELECT * INTO v_batch FROM public.product_batches
        WHERE id = v_ret.batch_id AND product_id = v_ret.product_id AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Associated product batch was not found.';
        END IF;

        v_batch_held := GREATEST(0.000, public.get_batch_active_return_holds(p_business_id, v_ret.batch_id) - v_remaining_approved);
        IF v_handover_qty > (v_batch.remaining_quantity - v_batch_held) THEN
            RAISE EXCEPTION 'Handover quantity (%) exceeds available unreserved batch stock (%).', v_handover_qty, (v_batch.remaining_quantity - v_batch_held);
        END IF;

        UPDATE public.product_batches
        SET remaining_quantity = remaining_quantity - v_handover_qty, updated_at = NOW()
        WHERE id = v_ret.batch_id AND business_id = p_business_id;

        GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
        IF v_updated_rows <> 1 THEN
            RAISE EXCEPTION 'Batch handover update failed: expected 1 row updated, updated % rows.', v_updated_rows;
        END IF;
    ELSE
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

        IF v_handover_qty > (v_unbatched_stock - v_unbatched_active_holds) THEN
            RAISE EXCEPTION 'Handover quantity (%) exceeds available unbatched stock (%).', v_handover_qty, (v_unbatched_stock - v_unbatched_active_holds);
        END IF;
    END IF;

    -- Insert stock movement (Executed as tweb_batch_mutator via ownership transfer)
    INSERT INTO public.stock_movements (
        business_id, product_id, quantity_change, movement_type, notes,
        created_by, reference, movement_date
    ) VALUES (
        p_business_id, v_ret.product_id, -v_handover_qty, 'return',
        format('Physical return handover to vendor (%s): %s', v_ret.supplier_name, COALESCE(p_notes, 'No notes')),
        v_uid, 'RETURN-' || p_return_id::text, COALESCE(p_return_date, v_business_today)
    );

    IF (v_total_handed_over + v_handover_qty) >= v_approved_qty THEN
        v_new_status := 'returned_to_vendor';
    ELSE
        v_new_status := 'approved_for_return';
    END IF;

    UPDATE public.supplier_returns
    SET status = v_new_status,
        returned_to_vendor_at = CASE WHEN v_new_status = 'returned_to_vendor' THEN COALESCE(returned_to_vendor_at, NOW()) ELSE NULL END,
        physical_returned_by = btrim(p_returned_by_person),
        total_handed_over_quantity = COALESCE(total_handed_over_quantity, 0.000) + v_handover_qty,
        updated_at = NOW()
    WHERE id = p_return_id AND business_id = p_business_id;

    RETURN jsonb_build_object(
        'success', true,
        'return_id', p_return_id,
        'handover_id', v_new_handover_id,
        'status', v_new_status,
        'handed_over_quantity', v_handover_qty
    );
END;
$$;

ALTER FUNCTION public.record_physical_return(UUID, UUID, DATE, TEXT, TEXT, NUMERIC, UUID) OWNER TO tweb_batch_mutator;
REVOKE ALL ON FUNCTION public.record_physical_return(UUID, UUID, DATE, TEXT, TEXT, NUMERIC, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_physical_return(UUID, UUID, DATE, TEXT, TEXT, NUMERIC, UUID) TO authenticated, service_role;


--------------------------------------------------------------------------------
-- 7. RPC: RECORD DAMAGE DISPOSALS (Least-Privilege tweb_batch_mutator Execution)
--------------------------------------------------------------------------------
CREATE OR REPLACE FUNCTION public.record_damage_disposal(
    p_business_id UUID,
    p_product_id UUID,
    p_batch_id UUID DEFAULT NULL,
    p_quantity NUMERIC DEFAULT 0,
    p_reason TEXT DEFAULT 'spoilage',
    p_cost NUMERIC DEFAULT NULL,
    p_notes TEXT DEFAULT NULL,
    p_photo_url TEXT DEFAULT NULL,
    p_idempotency_key UUID DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_uid UUID := auth.uid();
    v_norm_qty NUMERIC(12,3);
    v_norm_cost NUMERIC(12,2);
    v_norm_photo_url TEXT;
    v_norm_notes TEXT;
    v_current_stock NUMERIC;
    v_purchase_price NUMERIC;
    v_track_expiry BOOLEAN;
    v_batch RECORD;
    v_batch_held NUMERIC := 0.000;
    v_updated_rows INT;
    v_disposal_id UUID;
    v_payload_json JSONB;
    v_payload_hash TEXT;
    v_existing_disposal RECORD;
    v_constraint_name TEXT;
    v_business_today DATE := timezone('Asia/Kolkata', NOW())::date;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'Idempotency key is mandatory for recording damage disposal.';
    END IF;

    IF p_product_id IS NULL THEN
        RAISE EXCEPTION 'Product ID is required for damage disposal.';
    END IF;

    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Disposal quantity must be greater than zero.';
    END IF;

    v_norm_qty := ROUND(p_quantity, 3);
    IF v_norm_qty <= 0 THEN
        RAISE EXCEPTION 'Disposal quantity must be greater than zero after 3-decimal precision normalization.';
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
        RAISE EXCEPTION 'Access denied: Only Owner or Admin can record damage disposal and stock write-offs.';
    END IF;

    v_norm_photo_url := NULLIF(btrim(COALESCE(p_photo_url, '')), '');
    v_norm_notes := NULLIF(btrim(COALESCE(p_notes, '')), '');

    IF p_cost IS NOT NULL AND p_cost < 0 THEN
        RAISE EXCEPTION 'Cost cannot be negative.';
    END IF;

    v_payload_json := jsonb_build_object(
        'product_id', p_product_id,
        'batch_id', p_batch_id,
        'quantity', v_norm_qty,
        'reason', lower(btrim(COALESCE(p_reason, 'spoilage'))),
        'cost', p_cost,
        'notes', v_norm_notes,
        'photo_url', v_norm_photo_url
    );
    v_payload_hash := md5(v_payload_json::TEXT);

    -- RESOLVE IDEMPOTENCY CONFLICT BEFORE ANY INVENTORY MUTATIONS
    SELECT * INTO v_existing_disposal
    FROM public.stock_disposals
    WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

    IF v_existing_disposal.id IS NOT NULL THEN
        IF v_existing_disposal.product_id <> p_product_id THEN
            RAISE EXCEPTION 'Idempotency key collision: this key was already used for a different disposal product.';
        END IF;
        IF v_existing_disposal.payload_hash IS DISTINCT FROM v_payload_hash THEN
            RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different disposal payload.';
        END IF;

        RETURN jsonb_build_object(
            'success', true,
            'disposal_id', v_existing_disposal.id,
            'duplicate_prevented', true
        );
    END IF;

    -- Lock product row FOR UPDATE before reading purchase price & stock quantity & track_expiry
    SELECT stock_quantity, purchase_price, track_expiry
    INTO v_current_stock, v_purchase_price, v_track_expiry
    FROM public.products
    WHERE id = p_product_id AND business_id = p_business_id
    FOR UPDATE;

    IF v_current_stock IS NULL THEN
        RAISE EXCEPTION 'Product not found in the selected business.';
    END IF;

    -- Second idempotency lookup after acquiring product FOR UPDATE lock to resolve concurrent races
    SELECT * INTO v_existing_disposal
    FROM public.stock_disposals
    WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

    IF v_existing_disposal.id IS NOT NULL THEN
        IF v_existing_disposal.product_id <> p_product_id THEN
            RAISE EXCEPTION 'Idempotency key collision: this key was already used for a different disposal product.';
        END IF;
        IF v_existing_disposal.payload_hash IS DISTINCT FROM v_payload_hash THEN
            RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different disposal payload.';
        END IF;

        RETURN jsonb_build_object(
            'success', true,
            'disposal_id', v_existing_disposal.id,
            'duplicate_prevented', true
        );
    END IF;

    IF v_norm_qty > v_current_stock THEN
        RAISE EXCEPTION 'Disposal quantity (%) exceeds available product stock (%).', v_norm_qty, v_current_stock;
    END IF;

    -- Expiry batch validation: require p_batch_id when products.track_expiry = true
    IF COALESCE(v_track_expiry, false) AND p_batch_id IS NULL THEN
        RAISE EXCEPTION 'Batch selection is mandatory for expiry-tracked products during disposal.';
    END IF;

    -- Manual cost audit: whenever p_cost is explicitly supplied, append audit note identifying amount and user ID (even if purchase_price is NULL)
    IF p_cost IS NOT NULL AND p_cost >= 0 THEN
        v_norm_cost := ROUND(p_cost, 2);
        v_norm_notes := CONCAT(COALESCE(v_norm_notes, ''), ' [Manual cost override: ₹', v_norm_cost, ' by user ', v_uid, ']');
    ELSE
        v_norm_cost := ROUND(v_norm_qty * COALESCE(v_purchase_price, 0.00), 2);
    END IF;

    IF p_batch_id IS NOT NULL THEN
        SELECT * INTO v_batch FROM public.product_batches
        WHERE id = p_batch_id AND product_id = p_product_id AND business_id = p_business_id
        FOR UPDATE;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Specified batch does not belong to this product and business.';
        END IF;

        -- Prevent disposal from consuming batch quantities reserved by pending or approved supplier returns
        v_batch_held := COALESCE(public.get_batch_active_return_holds(p_business_id, p_batch_id), 0.000);
        IF v_norm_qty > (v_batch.remaining_quantity - v_batch_held) THEN
            RAISE EXCEPTION 'Disposal quantity (%) exceeds available unreserved batch stock (% remaining, % reserved by supplier returns).', v_norm_qty, v_batch.remaining_quantity, v_batch_held;
        END IF;
    END IF;

    -- CLAIM IDEMPOTENCY KEY BY INSERTING stock_disposals ROW BEFORE ANY BATCH DEDUCTION OR STOCK MOVEMENT
    BEGIN
        INSERT INTO public.stock_disposals (
            business_id, product_id, batch_id, quantity, reason, cost, submitted_cost,
            notes, photo_url, idempotency_key, payload_hash, disposed_by
        ) VALUES (
            p_business_id, p_product_id, p_batch_id, v_norm_qty, lower(btrim(COALESCE(p_reason, 'spoilage'))),
            v_norm_cost, v_norm_cost, v_norm_notes, v_norm_photo_url, p_idempotency_key, v_payload_hash, v_uid
        ) RETURNING id INTO v_disposal_id;
    EXCEPTION WHEN unique_violation THEN
        GET STACKED DIAGNOSTICS v_constraint_name = constraint_name;
        IF v_constraint_name IN ('idx_stock_disposals_idempotency', 'stock_disposals_business_id_idempotency_key_idx') THEN
            SELECT * INTO v_existing_disposal
            FROM public.stock_disposals
            WHERE business_id = p_business_id AND idempotency_key = p_idempotency_key;

            IF v_existing_disposal.id IS NOT NULL THEN
                IF v_existing_disposal.product_id <> p_product_id THEN
                    RAISE EXCEPTION 'Idempotency key collision: this key was already used for a different disposal product.';
                END IF;
                IF v_existing_disposal.payload_hash IS DISTINCT FROM v_payload_hash THEN
                    RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different disposal payload.';
                END IF;

                RETURN jsonb_build_object(
                    'success', true,
                    'disposal_id', v_existing_disposal.id,
                    'duplicate_prevented', true
                );
            END IF;
        END IF;
        RAISE;
    END;

    -- ONLY AFTER SUCCESSFULLY CLAIMING DISPOSAL ROW, MUTATE BATCH STOCK AND INSERT STOCK MOVEMENT ATOMICALLY
    IF p_batch_id IS NOT NULL THEN
        UPDATE public.product_batches
        SET remaining_quantity = remaining_quantity - v_norm_qty, updated_at = NOW()
        WHERE id = p_batch_id AND business_id = p_business_id;

        GET DIAGNOSTICS v_updated_rows = ROW_COUNT;
        IF v_updated_rows <> 1 THEN
            RAISE EXCEPTION 'Batch disposal update failed: expected 1 row updated, updated % rows.', v_updated_rows;
        END IF;
    END IF;

    INSERT INTO public.stock_movements (
        business_id, product_id, quantity_change, movement_type, notes,
        created_by, reference, movement_date
    ) VALUES (
        p_business_id, p_product_id, -v_norm_qty, 'damage',
        format('Damage disposal write-off (%s): %s', lower(btrim(COALESCE(p_reason, 'spoilage'))), COALESCE(v_norm_notes, 'No notes')),
        v_uid, 'DISPOSAL-' || v_disposal_id::text, v_business_today
    );

    RETURN jsonb_build_object(
        'success', true,
        'disposal_id', v_disposal_id,
        'quantity', v_norm_qty,
        'cost', v_norm_cost
    );
END;
$$;

ALTER FUNCTION public.record_damage_disposal(UUID, UUID, UUID, NUMERIC, TEXT, NUMERIC, TEXT, TEXT, UUID) OWNER TO tweb_batch_mutator;
REVOKE ALL ON FUNCTION public.record_damage_disposal(UUID, UUID, UUID, NUMERIC, TEXT, NUMERIC, TEXT, TEXT, UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.record_damage_disposal(UUID, UUID, UUID, NUMERIC, TEXT, NUMERIC, TEXT, TEXT, UUID) TO authenticated, service_role;


--------------------------------------------------------------------------------
-- 8. RPC: RECORD SUPPLIER RETURN PARTIAL PAYMENT (Preserves Agreed Refund Target)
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
    v_norm_method TEXT;
    v_payload_json JSONB;
    v_payload_hash TEXT;
    v_existing_payment RECORD;
BEGIN
    IF v_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'Idempotency key is mandatory for recording supplier return partial payments.';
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

    v_norm_method := upper(btrim(COALESCE(p_payment_method, 'CASH')));
    IF v_norm_method NOT IN ('CASH', 'BANK_TRANSFER', 'CHEQUE', 'CREDIT_NOTE', 'UPI', 'OTHER') THEN
        RAISE EXCEPTION 'Invalid payment method: %. Supported methods are CASH, BANK_TRANSFER, CHEQUE, CREDIT_NOTE, UPI, OTHER.', v_norm_method;
    END IF;

    -- Lock supplier_return record FIRST to serialize with archive / handover operations
    SELECT * INTO v_ret FROM public.supplier_returns
    WHERE id = p_return_id AND business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Supplier return request not found.';
    END IF;

    -- Immediately reject payment if return is archived or rejected
    IF v_ret.status IS NULL OR v_ret.status IN ('rejected', 'archived') THEN
        RAISE EXCEPTION 'Cannot record refund payment for a supplier return request with status: %.', v_ret.status;
    END IF;

    -- Authoritative agreed refund amount (v_ret.refund_expected_amount represents agreed/expected monetary refund target)
    v_total_agreed := ROUND(COALESCE(v_ret.refund_expected_amount, 0.00), 2);

    IF v_total_agreed <= 0.00 OR ((v_total_agreed)::TEXT IN ('NaN', 'Infinity', '-Infinity')) THEN
        RAISE EXCEPTION 'Cannot record refund payment: no valid monetary refund amount has been agreed for this supplier return.';
    END IF;

    -- Idempotency check BEFORE balance calculation and overpayment validation
    IF p_idempotency_key IS NOT NULL THEN
        v_payload_json := jsonb_build_object(
            'return_id', p_return_id,
            'amount', v_norm_amount,
            'payment_method', v_norm_method,
            'payment_date', p_payment_date,
            'reference', btrim(COALESCE(p_reference, '')),
            'notes', NULLIF(btrim(COALESCE(p_notes, '')), '')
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
        p_business_id, p_return_id, v_norm_amount, v_norm_method, p_payment_date,
        NULLIF(btrim(p_reference), ''), NULLIF(btrim(p_notes), ''), p_idempotency_key, v_payload_hash, v_uid
    ) RETURNING id INTO v_new_payment_id;

    v_total_paid := v_total_paid + v_norm_amount;
    IF v_total_paid >= v_total_agreed THEN
        v_new_status := 'received';
    ELSE
        v_new_status := 'not_received';
    END IF;

    -- Update refund status and actual refund amount (amount received)
    UPDATE public.supplier_returns
    SET refund_status = v_new_status,
        refund_amount = v_total_paid,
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


--------------------------------------------------------------------------------
-- 9. RPC: ARCHIVE / DELETE SUPPLIER RETURN REQUEST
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

    -- Lock supplier return row FOR UPDATE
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

    -- Check if any physical handovers exist
    SELECT COUNT(*) INTO v_handovers_count
    FROM public.supplier_return_handovers
    WHERE supplier_return_id = p_return_id AND business_id = p_business_id;

    IF v_handovers_count > 0 THEN
        RAISE EXCEPTION 'Cannot archive supplier return request because physical handovers exist.';
    END IF;

    -- Check if any refund payments or unpaid expected refunds exist
    SELECT COUNT(*) INTO v_payments_count
    FROM public.supplier_return_payments
    WHERE supplier_return_id = p_return_id AND business_id = p_business_id;

    IF v_payments_count > 0
       OR v_ret.refund_status = 'received'
       OR COALESCE(v_ret.refund_expected_amount, 0) > 0
       OR COALESCE(v_ret.refund_amount, 0) > 0
       OR v_ret.refund_received_date IS NOT NULL THEN
        RAISE EXCEPTION 'Cannot archive supplier_return because refund payments or unpaid expected refunds exist.';
    END IF;

    -- Archive the request using supported 'archived' status and audit notes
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

-- Revoke temporary CREATE privilege on schema public from tweb_batch_mutator
REVOKE CREATE ON SCHEMA public FROM tweb_batch_mutator;

COMMIT;
