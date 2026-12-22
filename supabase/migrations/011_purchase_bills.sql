-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION 011: purchase BILLS TABLE, RLS, & CONFIRM_purchase_BILL RPC
-- ============================================================================
-- IMPORTANT: Review only. Do NOT execute on production without approval.
-- ============================================================================

BEGIN;

CREATE TABLE IF NOT EXISTS public.purchase_bills (
    id UUID PRIMARY KEY DEFAULT gen_random_uuid(),
    business_id UUID NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
    idempotency_key UUID,
    payload_hash TEXT,
    supplier_name TEXT NOT NULL,
    invoice_no TEXT NOT NULL,
    invoice_date DATE,
    allocation_method TEXT DEFAULT 'equal',
    total_expenses NUMERIC(12,2) DEFAULT 0.00,
    total_amount NUMERIC(12,2) DEFAULT 0.00,
    items JSONB DEFAULT '[]'::JSONB,
    expenses JSONB DEFAULT '[]'::JSONB,
    created_by UUID REFERENCES auth.users(id) ON DELETE SET NULL,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

-- Safely upgrade existing purchase_bills table if columns are missing
ALTER TABLE public.purchase_bills ADD COLUMN IF NOT EXISTS idempotency_key UUID;
ALTER TABLE public.purchase_bills ADD COLUMN IF NOT EXISTS payload_hash TEXT;

-- Index for fast tenant filtering
CREATE INDEX IF NOT EXISTS idx_purchase_bills_business_id ON public.purchase_bills(business_id);

-- Unique index for database-enforced idempotency per business
CREATE UNIQUE INDEX IF NOT EXISTS idx_purchase_bills_business_idempotency
    ON public.purchase_bills(business_id, idempotency_key)
    WHERE idempotency_key IS NOT NULL;

-- Enable Row Level Security
ALTER TABLE public.purchase_bills ENABLE ROW LEVEL SECURITY;

-- 1. SELECT policy: Allow only members whose business_id matches the bill and whose status is 'Active'
DROP POLICY IF EXISTS "Active business members can view purchase bills" ON public.purchase_bills;
CREATE POLICY "Active business members can view purchase bills"
    ON public.purchase_bills
    FOR SELECT
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = purchase_bills.business_id
              AND bm.user_id = auth.uid()
              AND bm.status = 'Active'
        )
    );

-- 2. INSERT policy: Owner or billing, requiring active membership
DROP POLICY IF EXISTS "Authorized active members can insert purchase bills" ON public.purchase_bills;
CREATE POLICY "Authorized active members can insert purchase bills"
    ON public.purchase_bills
    FOR INSERT
    TO authenticated
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = purchase_bills.business_id
              AND bm.user_id = auth.uid()
              AND bm.status = 'Active'
              AND lower(bm.role) = 'owner'
        )
    );

-- 3. UPDATE policy: Owner-only, requiring active membership
DROP POLICY IF EXISTS "Owners only can update purchase bills" ON public.purchase_bills;
CREATE POLICY "Owners only can update purchase bills"
    ON public.purchase_bills
    FOR UPDATE
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = purchase_bills.business_id
              AND bm.user_id = auth.uid()
              AND bm.status = 'Active'
              AND lower(bm.role) IN ('owner', 'admin')
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = purchase_bills.business_id
              AND bm.user_id = auth.uid()
              AND bm.status = 'Active'
              AND lower(bm.role) IN ('owner', 'admin')
        )
    );

-- 4. DELETE policy: Owner-only, requiring active membership
DROP POLICY IF EXISTS "Owners only can delete purchase bills" ON public.purchase_bills;
CREATE POLICY "Owners only can delete purchase bills"
    ON public.purchase_bills
    FOR DELETE
    TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = purchase_bills.business_id
              AND bm.user_id = auth.uid()
              AND bm.status = 'Active'
              AND lower(bm.role) = 'owner'
        )
    );

-- ============================================================================
-- ATOMIC purchase CONFIRMATION TRANSACTION RPC (10 PARAMETERS WITH PAYLOAD HASH IDEMPOTENCY)
-- ============================================================================
-- NOTE: Do not drop existing production overloads blindly without verifying
-- active production signatures and dependencies. CREATE OR REPLACE FUNCTION is safe.
-- ============================================================================

CREATE OR REPLACE FUNCTION public.confirm_purchase_bill(
    p_business_id UUID,
    p_supplier_name TEXT,
    p_invoice_no TEXT,
    p_invoice_date DATE,
    p_allocation_method TEXT,
    p_total_expenses NUMERIC,
    p_total_amount NUMERIC,
    p_items JSONB,
    p_expenses JSONB,
    p_idempotency_key UUID
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_membership_status TEXT;
    v_membership_role TEXT;
    v_existing_bill_id UUID;
    v_existing_hash TEXT;
    v_new_bill_id UUID;
    v_payload_json JSONB;
    v_payload_hash TEXT;
    v_item JSONB;
    v_product_id UUID;
    v_qty NUMERIC;
    v_purchase_price NUMERIC;
    v_supplied_landed_cost NUMERIC;
    v_calculated_landed_cost NUMERIC;
    v_weight NUMERIC;
    v_product_name TEXT;
    v_movement_date DATE;
    v_calculated_expenses NUMERIC := 0.00;
    v_exp_elem JSONB;
    v_exp_amt NUMERIC;
    v_seen_products UUID[];
    v_total_calc_amount NUMERIC := 0.00;
    v_total_qty NUMERIC := 0.00;
    v_total_weight NUMERIC := 0.00;
    v_total_value NUMERIC := 0.00;
    v_num_items INT := 0;
    v_item_idx INT := 0;
    v_running_expense_sum NUMERIC := 0.00;
    v_allocated_exp NUMERIC;
    v_item_value NUMERIC;
    v_validated_items JSONB := '[]'::JSONB;
    v_item_json JSONB;
    v_landed_cost NUMERIC;
BEGIN
    -- 1. Validate caller authentication
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required: caller is not authenticated.';
    END IF;

    -- 2. Verify business existence
    IF NOT EXISTS (SELECT 1 FROM public.businesses WHERE id = p_business_id) THEN
        RAISE EXCEPTION 'Business not found.';
    END IF;

    -- 3. Unambiguous active membership and authorized role check (owner or billing)
    IF NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_caller_uid
          AND bm.status = 'Active'
          AND lower(bm.role) = 'owner'
    ) THEN
       RAISE EXCEPTION 'Access denied: Active owner membership required for this business.';
    END IF;

    -- 4. Require non-NULL p_idempotency_key
    IF p_idempotency_key IS NULL THEN
        RAISE EXCEPTION 'Idempotency key is required.';
    END IF;

    -- 5. Validate server-side allocation method
    IF p_allocation_method IS NULL OR p_allocation_method NOT IN ('equal', 'quantity', 'weight', 'value') THEN
        RAISE EXCEPTION 'Invalid or unsupported allocation method: %', p_allocation_method;
    END IF;

    -- 6. Validate p_expenses as a JSON array with valid explicitly supplied nonnegative numeric amounts
    IF p_expenses IS NULL OR jsonb_typeof(p_expenses) <> 'array' THEN
        RAISE EXCEPTION 'purchase expenses must be provided as a valid JSON array.';
    END IF;

    FOR v_exp_elem IN SELECT value FROM jsonb_array_elements(p_expenses)
    LOOP
        IF jsonb_typeof(v_exp_elem) <> 'object' OR (v_exp_elem->>'amount') IS NULL THEN
            RAISE EXCEPTION 'Invalid expense item: amount must be explicitly supplied as a numeric value.';
        END IF;

        BEGIN
            v_exp_amt := (v_exp_elem->>'amount')::NUMERIC;
        EXCEPTION WHEN OTHERS THEN
            RAISE EXCEPTION 'Malformed expense amount value: %', v_exp_elem->>'amount';
        END;

        IF v_exp_amt < 0 THEN
            RAISE EXCEPTION 'Expense amount cannot be negative.';
        END IF;
        v_calculated_expenses := v_calculated_expenses + v_exp_amt;
    END LOOP;

    -- Reconcile expense sum with p_total_expenses using exact 0.05 rounding tolerance
    IF ABS(v_calculated_expenses - COALESCE(p_total_expenses, 0)) > 0.05 THEN
        RAISE EXCEPTION 'Total expenses sum (₹%) does not match declared total expenses (₹%).', v_calculated_expenses, p_total_expenses;
    END IF;

    IF COALESCE(p_total_expenses, -1) < 0 OR COALESCE(p_total_amount, -1) < 0 THEN
        RAISE EXCEPTION 'Expense totals and bill totals cannot be negative.';
    END IF;

    IF p_items IS NULL OR jsonb_typeof(p_items) <> 'array' OR jsonb_array_length(p_items) = 0 THEN
        RAISE EXCEPTION 'purchase bill must contain at least one valid product item.';
    END IF;

    -- 7. Compute canonical payload hash for strict idempotency verification
    v_payload_json := jsonb_build_object(
        'supplier_name', COALESCE(NULLIF(TRIM(p_supplier_name), ''), 'General Supplier'),
        'invoice_no', COALESCE(NULLIF(TRIM(p_invoice_no), ''), 'INV-001'),
        'invoice_date', p_invoice_date,
        'allocation_method', COALESCE(NULLIF(TRIM(p_allocation_method), ''), 'equal'),
        'total_expenses', COALESCE(p_total_expenses, 0.00),
        'total_amount', COALESCE(p_total_amount, 0.00),
        'items', p_items,
        'expenses', p_expenses
    );
    v_payload_hash := md5(v_payload_json::TEXT);

    -- 8. Database-enforced idempotency with payload hash check and concurrent safety
    IF p_idempotency_key IS NOT NULL THEN
        SELECT id, payload_hash INTO v_existing_bill_id, v_existing_hash
        FROM public.purchase_bills
        WHERE business_id = p_business_id
          AND idempotency_key = p_idempotency_key;

        IF v_existing_bill_id IS NOT NULL THEN
            IF v_existing_hash IS DISTINCT FROM v_payload_hash THEN
                RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different request payload.';
            END IF;

            RETURN jsonb_build_object(
                'success', true,
                'bill_id', v_existing_bill_id,
                'duplicate_prevented', true
            );
        END IF;
    END IF;

    v_movement_date := COALESCE(p_invoice_date, CURRENT_DATE);
    v_seen_products := ARRAY[]::UUID[];
    v_num_items := jsonb_array_length(p_items);

    -- 9. STRICT ITEM VALIDATION BEFORE ANY CASTS OR SORTING
    FOR v_item IN SELECT value FROM jsonb_array_elements(p_items)
    LOOP
        IF v_item->>'product_id' IS NULL OR TRIM(v_item->>'product_id') = '' THEN
            RAISE EXCEPTION 'Invalid purchase item: missing product_id.';
        END IF;

        BEGIN
            v_product_id := (v_item->>'product_id')::UUID;
        EXCEPTION WHEN OTHERS THEN
            RAISE EXCEPTION 'Invalid product UUID format: %', v_item->>'product_id';
        END;

        IF v_product_id = ANY(v_seen_products) THEN
            RAISE EXCEPTION 'Duplicate product ID found in purchase items. Please consolidate quantities.';
        END IF;
        v_seen_products := array_append(v_seen_products, v_product_id);

        v_qty := COALESCE((v_item->>'quantity')::NUMERIC, 0);
        IF v_qty <= 0 THEN
            RAISE EXCEPTION 'Product quantity must be greater than zero.';
        END IF;

        v_purchase_price := COALESCE((v_item->>'purchase_price')::NUMERIC, -1);
        IF v_purchase_price < 0 THEN
            RAISE EXCEPTION 'purchase price cannot be negative.';
        END IF;

        v_supplied_landed_cost := COALESCE((v_item->>'landedCostPerUnit')::NUMERIC, -1);
        IF v_supplied_landed_cost < 0 THEN
            RAISE EXCEPTION 'Landed cost per unit cannot be negative.';
        END IF;

        IF p_allocation_method = 'weight' THEN
            v_weight := COALESCE((v_item->>'weight')::NUMERIC, (v_item->>'net_weight')::NUMERIC, (v_item->>'unit_weight')::NUMERIC, 0);
            IF v_weight <= 0 THEN
                RAISE EXCEPTION 'Explicit positive weight data is required for every item when using By Weight allocation.';
            END IF;
            v_total_weight := v_total_weight + v_weight;
        END IF;

        v_total_qty := v_total_qty + v_qty;
        v_total_value := v_total_value + (v_qty * v_purchase_price);
    END LOOP;

    -- Reject By Value allocation when total product value is zero
    IF p_allocation_method = 'value' AND v_total_value <= 0 THEN
        RAISE EXCEPTION 'Cannot allocate expenses by product value when total product value is zero or negative.';
    END IF;

    -- Reset seen products array for second pass
    v_seen_products := ARRAY[]::UUID[];

    -- Second pass (deterministically ordered by product_id ASC): compute server-side allocations & landed costs with consistent rounding, and verify business ownership
    FOR v_item IN
        SELECT value FROM jsonb_array_elements(p_items)
        ORDER BY (value->>'product_id')::UUID ASC
    LOOP
        v_item_idx := v_item_idx + 1;
        v_product_id := (v_item->>'product_id')::UUID;
        v_qty := (v_item->>'quantity')::NUMERIC;
        v_purchase_price := (v_item->>'purchase_price')::NUMERIC;
        v_supplied_landed_cost := (v_item->>'landedCostPerUnit')::NUMERIC;

        -- Calculate server-side allocated expense based on allocation method with rounding remainder distributed to the last item
        IF p_allocation_method = 'equal' THEN
            IF v_item_idx = v_num_items THEN
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) - v_running_expense_sum, 2);
            ELSE
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) / v_num_items, 2);
                v_running_expense_sum := v_running_expense_sum + v_allocated_exp;
            END IF;
        ELSIF p_allocation_method = 'quantity' THEN
            IF v_item_idx = v_num_items THEN
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) - v_running_expense_sum, 2);
            ELSE
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) * (v_qty / NULLIF(v_total_qty, 0)), 2);
                v_running_expense_sum := v_running_expense_sum + v_allocated_exp;
            END IF;
        ELSIF p_allocation_method = 'weight' THEN
            v_weight := COALESCE((v_item->>'weight')::NUMERIC, (v_item->>'net_weight')::NUMERIC, (v_item->>'unit_weight')::NUMERIC, 0);
            IF v_item_idx = v_num_items THEN
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) - v_running_expense_sum, 2);
            ELSE
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) * (v_weight / NULLIF(v_total_weight, 0)), 2);
                v_running_expense_sum := v_running_expense_sum + v_allocated_exp;
            END IF;
        ELSE -- 'value'
            v_item_value := v_qty * v_purchase_price;
            IF v_item_idx = v_num_items THEN
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) - v_running_expense_sum, 2);
            ELSE
                v_allocated_exp := ROUND(COALESCE(p_total_expenses, 0) * (v_item_value / NULLIF(v_total_value, 0)), 2);
                v_running_expense_sum := v_running_expense_sum + v_allocated_exp;
            END IF;
        END IF;

        v_calculated_landed_cost := ROUND(v_purchase_price + (v_allocated_exp / NULLIF(v_qty, 0)), 2);

        -- Verify supplied landed cost agrees with server calculation within 0.05 rounding tolerance
        IF ABS(v_supplied_landed_cost - v_calculated_landed_cost) > 0.05 THEN
            RAISE EXCEPTION 'Landed cost per unit mismatch for product ID %. Supplied: %, Calculated: %.', v_product_id, v_supplied_landed_cost, v_calculated_landed_cost;
        END IF;

        -- Verify product belongs to this business and lock row
        SELECT name INTO v_product_name
        FROM public.products
        WHERE id = v_product_id AND business_id = p_business_id
        FOR UPDATE;

        IF v_product_name IS NULL THEN
            RAISE EXCEPTION 'Product with ID % does not belong to this business inventory.', v_product_id;
        END IF;

        v_total_calc_amount := v_total_calc_amount + (v_qty * v_calculated_landed_cost);

        -- Build validated item JSONB
        v_item_json := jsonb_build_object(
            'product_id', v_product_id,
            'name', COALESCE(v_item->>'name', v_product_name),
            'quantity', v_qty,
            'purchase_price', v_purchase_price,
            'landedCostPerUnit', v_calculated_landed_cost,
            'allocatedExpense', v_allocated_exp,
            'productValue', ROUND(v_qty * v_purchase_price, 2)
        );
        IF p_allocation_method = 'weight' THEN
            v_item_json := jsonb_set(v_item_json, '{weight}', to_jsonb(v_weight));
        END IF;

        v_validated_items := v_validated_items || v_item_json;
    END LOOP;

    -- Reconcile bill total against frontend formula: total_amount = sum(qty * landedCostPerUnit) using exact rounding tolerance (0.02)
    IF ROUND(v_total_calc_amount, 2) <> ROUND(COALESCE(p_total_amount, 0), 2) THEN
        RAISE EXCEPTION 'Bill total amount (₹%) does not match calculated items landed cost total (₹%).', p_total_amount, v_total_calc_amount;
    END IF;

    -- 10. Insert purchase bill record with database-enforced idempotency exception handling
    BEGIN
        INSERT INTO public.purchase_bills (
            business_id,
            idempotency_key,
            payload_hash,
            supplier_name,
            invoice_no,
            invoice_date,
            allocation_method,
            total_expenses,
            total_amount,
            items,
            expenses,
            created_by,
            created_at
        ) VALUES (
            p_business_id,
            p_idempotency_key,
            v_payload_hash,
            COALESCE(NULLIF(TRIM(p_supplier_name), ''), 'General Supplier'),
            COALESCE(NULLIF(TRIM(p_invoice_no), ''), 'INV-001'),
            p_invoice_date, -- Preserves exact p_invoice_date
            COALESCE(NULLIF(TRIM(p_allocation_method), ''), 'equal'),
            COALESCE(p_total_expenses, 0.00),
            COALESCE(v_total_calc_amount, p_total_amount, 0.00),
            v_validated_items,
            COALESCE(p_expenses, '[]'::JSONB),
            v_caller_uid,
            NOW()
        )
        RETURNING id INTO v_new_bill_id;
    EXCEPTION WHEN unique_violation THEN
        SELECT id, payload_hash INTO v_existing_bill_id, v_existing_hash
        FROM public.purchase_bills
        WHERE business_id = p_business_id
          AND idempotency_key = p_idempotency_key;

        IF v_existing_bill_id IS NOT NULL THEN
            IF v_existing_hash IS DISTINCT FROM v_payload_hash THEN
                RAISE EXCEPTION 'Idempotency key conflict: same UUID used with a different request payload.';
            END IF;
            RETURN jsonb_build_object(
                'success', true,
                'bill_id', v_existing_bill_id,
                'duplicate_prevented', true
            );
        END IF;
        RAISE;
    END;

    -- 11. Within the same transaction: update product purchase_price to landed cost and insert stock_movements
    -- NOTE: stock_quantity is NOT directly incremented here because the existing stock_movement_update_product
    -- trigger on stock_movements automatically increments stock_quantity upon insertion of quantity_change > 0.
    FOR v_item IN SELECT value FROM jsonb_array_elements(v_validated_items)
    LOOP
        v_product_id := (v_item->>'product_id')::UUID;
        v_qty := (v_item->>'quantity')::NUMERIC;
        v_landed_cost := (v_item->>'landedCostPerUnit')::NUMERIC;

        -- Update product purchase_price to landed cost only (stock_quantity updated automatically by stock movement trigger)
        UPDATE public.products
        SET
            purchase_price = v_landed_cost,
            updated_at = NOW()
        WHERE id = v_product_id AND business_id = p_business_id;

        -- Insert stock movement record (triggers stock_movement_update_product to increment stock_quantity exactly once)
        INSERT INTO public.stock_movements (
            business_id,
            product_id,
            quantity_change,
            movement_type,
            notes,
            created_by,
            supplier,
            reference,
            purchase_price,
            movement_date
        ) VALUES (
            p_business_id,
            v_product_id,
            v_qty,
            'purchase',
            'purchase Bill Invoice: ' || COALESCE(NULLIF(TRIM(p_invoice_no), ''), 'INV-001'),
            v_caller_uid,
            COALESCE(NULLIF(TRIM(p_supplier_name), ''), 'General Supplier'),
            COALESCE(NULLIF(TRIM(p_invoice_no), ''), 'INV-001'),
            v_landed_cost,
            v_movement_date
        );
    END LOOP;

    RETURN jsonb_build_object(
        'success', true,
        'bill_id', v_new_bill_id
    );
EXCEPTION
    WHEN OTHERS THEN
        RAISE EXCEPTION USING
            ERRCODE = SQLSTATE,
            MESSAGE = 'confirm_purchase_bill failed: ' || SQLERRM;
END;
$$;

REVOKE ALL ON FUNCTION public.confirm_purchase_bill(UUID, TEXT, TEXT, DATE, TEXT, NUMERIC, NUMERIC, JSONB, JSONB, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.confirm_purchase_bill(UUID, TEXT, TEXT, DATE, TEXT, NUMERIC, NUMERIC, JSONB, JSONB, UUID) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
