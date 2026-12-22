-- ============================================================================
-- REVIEW-ONLY MIGRATION 033: PURCHASE BILL INTERNAL NUMBERING & BATCH/SALE COST CAPTURE
-- ============================================================================
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT APPROVAL.
-- ============================================================================

BEGIN;

-- 1. PURCHASE BILL SEQUENCES TABLE (One sequence per business using BIGINT, private table)
CREATE TABLE IF NOT EXISTS public.purchase_bill_sequences (
    business_id UUID PRIMARY KEY REFERENCES public.businesses(id) ON DELETE CASCADE,
    last_sequence BIGINT NOT NULL DEFAULT 0
);

ALTER TABLE public.purchase_bill_sequences ENABLE ROW LEVEL SECURITY;
REVOKE ALL ON public.purchase_bill_sequences FROM PUBLIC, anon, authenticated, service_role;

-- Add internal_bill_number column to purchase_bills
ALTER TABLE IF EXISTS public.purchase_bills
    ADD COLUMN IF NOT EXISTS internal_bill_number TEXT NULL;

-- Function to generate next internal bill number atomically per business using upsert & RETURNING
-- Supports INV-001 through INV-999 and beyond (INV-1000, INV-1001) without truncation
-- Restricted execution: accessible ONLY through trigger / owner context (no direct client execution)
CREATE OR REPLACE FUNCTION public.generate_purchase_bill_internal_number(p_business_id UUID)
RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_next BIGINT;
BEGIN
    INSERT INTO public.purchase_bill_sequences (business_id, last_sequence)
    VALUES (p_business_id, 1)
    ON CONFLICT (business_id) DO UPDATE
    SET last_sequence = public.purchase_bill_sequences.last_sequence + 1
    RETURNING last_sequence INTO v_next;

    RETURN 'INV-' || LPAD(v_next::TEXT, GREATEST(3, length(v_next::TEXT)), '0');
END;
$$;

REVOKE ALL ON FUNCTION public.generate_purchase_bill_internal_number(UUID) FROM PUBLIC, anon, authenticated, service_role;

-- BEFORE INSERT trigger function to make numbering server-authoritative (ignoring user input)
-- Uses valid block closure (END; instead of END IF after RETURN NEW)
CREATE OR REPLACE FUNCTION public.assign_purchase_bill_internal_number()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    -- Server-authoritative: ignore any user-supplied internal bill number
    NEW.internal_bill_number := public.generate_purchase_bill_internal_number(NEW.business_id);
    RETURN NEW;
END;
$$;

REVOKE ALL ON FUNCTION public.assign_purchase_bill_internal_number() FROM PUBLIC, anon, authenticated;

DROP TRIGGER IF EXISTS trg_assign_purchase_bill_internal_number ON public.purchase_bills;
CREATE TRIGGER trg_assign_purchase_bill_internal_number
    BEFORE INSERT ON public.purchase_bills
    FOR EACH ROW
    EXECUTE FUNCTION public.assign_purchase_bill_internal_number();

-- Backfill only NULL internal_bill_number values, synchronizing with highest existing numeric sequence
DO $$
DECLARE
    r RECORD;
    v_biz UUID;
    v_seq BIGINT;
    v_existing_seq BIGINT;
    v_max_suffix BIGINT;
    v_inv TEXT;
    v_suffix_str TEXT;
    v_num BIGINT;
BEGIN
    -- Ensure sequence row exists for every business
    INSERT INTO public.purchase_bill_sequences (business_id, last_sequence)
    SELECT DISTINCT b.id, 0 FROM public.businesses b
    ON CONFLICT (business_id) DO NOTHING;

    FOR v_biz IN SELECT DISTINCT business_id FROM public.purchase_bills
    LOOP
        -- Read existing sequence counter
        SELECT COALESCE(last_sequence, 0) INTO v_existing_seq
        FROM public.purchase_bill_sequences
        WHERE business_id = v_biz;

        -- Calculate highest valid existing internal invoice suffix procedurally with overflow check
        v_max_suffix := 0;
        FOR r IN SELECT internal_bill_number FROM public.purchase_bills WHERE business_id = v_biz AND internal_bill_number IS NOT NULL AND internal_bill_number ~ '^INV-[0-9]+$'
        LOOP
            v_suffix_str := substring(r.internal_bill_number FROM 'INV-([0-9]+)');
            IF length(v_suffix_str) > 19 OR (length(v_suffix_str) = 19 AND v_suffix_str > '9223372036854775807') THEN
                RAISE EXCEPTION 'Internal bill number suffix exceeds supported BIGINT range: %', r.internal_bill_number;
            END IF;
            v_num := v_suffix_str::BIGINT;
            v_max_suffix := GREATEST(v_max_suffix, v_num);
        END LOOP;

        -- Set working sequence to GREATEST(existing_sequence_counter, maximum_valid_suffix)
        v_seq := GREATEST(COALESCE(v_existing_seq, 0), v_max_suffix);

        -- Backfill rows where internal_bill_number IS NULL in created_at/id order
        FOR r IN SELECT id FROM public.purchase_bills WHERE business_id = v_biz AND internal_bill_number IS NULL ORDER BY created_at ASC, id ASC
        LOOP
            v_seq := v_seq + 1;
            v_inv := 'INV-' || LPAD(v_seq::TEXT, GREATEST(3, length(v_seq::TEXT)), '0');

            UPDATE public.purchase_bills
            SET internal_bill_number = v_inv
            WHERE id = r.id;
        END LOOP;

        -- Synchronize final sequence counter (never reducing existing counter)
        UPDATE public.purchase_bill_sequences
        SET last_sequence = v_seq
        WHERE business_id = v_biz;
    END LOOP;
END $$;

-- Enforce NOT NULL and unique index constraint on (business_id, internal_bill_number)
ALTER TABLE public.purchase_bills ALTER COLUMN internal_bill_number SET NOT NULL;

DROP INDEX IF EXISTS idx_purchase_bills_business_internal_no;
CREATE UNIQUE INDEX idx_purchase_bills_business_internal_no
    ON public.purchase_bills(business_id, internal_bill_number);


-- 2. BATCH LANDED COST & SALE ITEM COST CAPTURE
ALTER TABLE IF EXISTS public.product_batches
    ADD COLUMN IF NOT EXISTS landed_cost_per_unit NUMERIC(10,4) NULL;

ALTER TABLE IF EXISTS public.product_batch_movements
    ADD COLUMN IF NOT EXISTS purchase_bill_id UUID REFERENCES public.purchase_bills(id) ON DELETE RESTRICT NULL;

ALTER TABLE IF EXISTS public.sale_items
    ADD COLUMN IF NOT EXISTS cost_price_at_sale NUMERIC(10,4) NULL;


-- 3. PURCHASE FINALIZATION HELPER RENAMING & WRAPPER (Using exact argument type vector check)
DO $$
DECLARE
    v_func_oid OID;
BEGIN
    SELECT p.oid INTO v_func_oid
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'finalize_purchase_bill_stock'
      AND oidvectortypes(p.proargtypes) = 'uuid, uuid, jsonb, uuid';

    IF v_func_oid IS NOT NULL THEN
        ALTER FUNCTION public.finalize_purchase_bill_stock(uuid, uuid, jsonb, uuid)
        RENAME TO finalize_purchase_bill_stock_before_expiry_batches;
    END IF;
END $$;

-- Verify helper exists with exact signature before revoking direct execution or abort migration
DO $$
DECLARE
    v_helper_exists BOOLEAN;
BEGIN
    SELECT EXISTS (
        SELECT 1 FROM pg_proc p
        JOIN pg_namespace n ON n.oid = p.pronamespace
        WHERE n.nspname = 'public' AND p.proname = 'finalize_purchase_bill_stock_before_expiry_batches'
          AND oidvectortypes(p.proargtypes) = 'uuid, uuid, jsonb, uuid'
    ) INTO v_helper_exists;

    IF NOT v_helper_exists THEN
        RAISE EXCEPTION 'Migration abort: Helper finalize_purchase_bill_stock_before_expiry_batches(uuid, uuid, jsonb, uuid) does not exist in public schema.';
    ELSE
        -- Revoke direct client execution. SECURITY DEFINER wrapper retains execution privileges via function owner context.
        REVOKE ALL ON FUNCTION public.finalize_purchase_bill_stock_before_expiry_batches(uuid, uuid, jsonb, uuid) FROM PUBLIC, anon, authenticated, service_role;
    END IF;
END $$;

-- Create wrapper under original function name (SECURITY DEFINER allows wrapper to execute the renamed helper)
CREATE OR REPLACE FUNCTION public.finalize_purchase_bill_stock(
  p_business_id uuid,
  p_bill_id uuid,
  p_product_updates jsonb,
  p_idempotency_key uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_result jsonb;
  v_bill public.purchase_bills%ROWTYPE;
  v_item jsonb;
  v_product_id uuid;
  v_qty numeric;
  v_landed_cost numeric;
  v_track_expiry boolean;
  v_update_entry jsonb;
  v_expiry_date date;
  v_manufacture_date date;
  v_batch_id uuid;
  v_product_name text;
  v_invoice_no text;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Authentication required.'; END IF;

  PERFORM set_config('app.expiry_batch_mutation', 'on', true);
  v_result := public.finalize_purchase_bill_stock_before_expiry_batches(
    p_business_id, p_bill_id, p_product_updates, p_idempotency_key
  );
  PERFORM set_config('app.expiry_batch_mutation', '', true);

  IF COALESCE((v_result->>'duplicate_prevented')::boolean, false) THEN
    RETURN v_result;
  END IF;

  SELECT pb.* INTO v_bill
  FROM public.purchase_bills AS pb
  WHERE pb.id = p_bill_id AND pb.business_id = p_business_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Purchase bill not found after finalization.'; END IF;

  v_invoice_no := v_bill.invoice_no;
  FOR v_item IN SELECT elem.value FROM jsonb_array_elements(v_bill.items) AS elem(value)
  LOOP
    v_product_id := (v_item->>'product_id')::uuid;
    v_qty := (v_item->>'quantity')::numeric;
    v_landed_cost := COALESCE((v_item->>'landedCostPerUnit')::numeric, (v_item->>'purchase_price')::numeric);

    SELECT p.track_expiry, p.name INTO v_track_expiry, v_product_name
    FROM public.products AS p
    WHERE p.id = v_product_id AND p.business_id = p_business_id;
    IF NOT FOUND THEN RAISE EXCEPTION 'Product % not found during batch creation.', v_product_id; END IF;

    SELECT entries.value INTO v_update_entry
    FROM jsonb_array_elements(p_product_updates) AS entries(value)
    WHERE (entries.value->>'product_id')::uuid = v_product_id;

    -- Create batch only for expiry-tracked products with valid expiry date from frontend update entry
    IF v_track_expiry THEN
      v_expiry_date := NULLIF(v_update_entry->>'expiry_date', '')::date;
      v_manufacture_date := NULLIF(v_update_entry->>'manufacture_date', '')::date;
      IF v_expiry_date IS NULL THEN
        RAISE EXCEPTION 'Expiry date is required for tracked product "%" in purchase bill %.', v_product_name, v_invoice_no;
      END IF;
      IF v_manufacture_date IS NOT NULL AND v_manufacture_date > v_expiry_date THEN
        RAISE EXCEPTION 'Manufacture date cannot be after expiry date for product "%".', v_product_name;
      END IF;

      INSERT INTO public.product_batches (
        business_id, product_id, batch_number, manufacture_date, expiry_date,
        received_quantity, remaining_quantity, landed_cost_per_unit, source_type,
        purchase_bill_id, received_at, created_by
      ) VALUES (
        p_business_id, v_product_id, NULLIF(btrim(v_update_entry->>'batch_number'), ''),
        v_manufacture_date, v_expiry_date, v_qty, v_qty, v_landed_cost,
        'purchase', p_bill_id, now(), v_uid
      ) RETURNING id INTO v_batch_id;

      INSERT INTO public.product_batch_movements (
        business_id, product_id, batch_id, movement_type, quantity_change,
        purchase_bill_id, reference, notes, created_by
      ) VALUES (
        p_business_id, v_product_id, v_batch_id, 'purchase_receipt', v_qty,
        p_bill_id, v_invoice_no, 'Purchase receipt batch', v_uid
      );
    END IF;
  END LOOP;

  RETURN COALESCE(v_result, jsonb_build_object('success', true, 'bill_id', p_bill_id));
END;
$$;

REVOKE ALL ON FUNCTION public.finalize_purchase_bill_stock(uuid, uuid, jsonb, uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.finalize_purchase_bill_stock(uuid, uuid, jsonb, uuid) TO authenticated, service_role;


-- 4. FUNCTION OWNERSHIP AND PRIVILEGE ASSERTIONS
DO $$
DECLARE
    v_wrapper_owner NAME;
    v_helper_owner NAME;
    v_helper_oid OID;
    v_sale_owner NAME;
    v_sale_helper_owner NAME;
    v_sale_helper_oid OID;
    v_trg_owner NAME;
    v_gen_owner NAME;
BEGIN
    -- 1. Verify finalize_purchase_bill_stock owner matches helper owner and wrapper has EXECUTE privilege
    SELECT pg_get_userbyid(p.proowner), p.oid INTO v_wrapper_owner, v_helper_oid
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'finalize_purchase_bill_stock'
      AND oidvectortypes(p.proargtypes) = 'uuid, uuid, jsonb, uuid';

    SELECT pg_get_userbyid(p.proowner), p.oid INTO v_helper_owner, v_helper_oid
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'finalize_purchase_bill_stock_before_expiry_batches'
      AND oidvectortypes(p.proargtypes) = 'uuid, uuid, jsonb, uuid';

    IF v_helper_owner IS NULL THEN
        RAISE EXCEPTION 'Migration abort: Helper finalize_purchase_bill_stock_before_expiry_batches(uuid, uuid, jsonb, uuid) does not exist in public schema.';
    END IF;

    IF v_wrapper_owner IS DISTINCT FROM v_helper_owner THEN
        RAISE EXCEPTION 'Migration abort: Owner of finalize_purchase_bill_stock (%) does not match owner of finalize_purchase_bill_stock_before_expiry_batches (%)', v_wrapper_owner, v_helper_owner;
    END IF;

    IF NOT has_function_privilege(v_wrapper_owner, v_helper_oid, 'EXECUTE') THEN
        RAISE EXCEPTION 'Migration abort: Wrapper owner (%) lacks EXECUTE privilege on finalize_purchase_bill_stock_before_expiry_batches', v_wrapper_owner;
    END IF;

    -- 2. Verify complete_sale_transaction owner matches sale helper owner and wrapper has EXECUTE privilege
    SELECT pg_get_userbyid(p.proowner) INTO v_sale_owner
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'complete_sale_transaction'
      AND oidvectortypes(p.proargtypes) = 'uuid, uuid, uuid, text, text, numeric, numeric, numeric, jsonb, numeric';

    SELECT pg_get_userbyid(p.proowner), p.oid INTO v_sale_helper_owner, v_sale_helper_oid
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'complete_sale_transaction_before_expiry_batches'
      AND oidvectortypes(p.proargtypes) = 'uuid, uuid, uuid, text, text, numeric, numeric, numeric, jsonb, numeric';

    IF v_sale_helper_owner IS NULL THEN
        RAISE EXCEPTION 'Migration abort: Helper complete_sale_transaction_before_expiry_batches(uuid, uuid, uuid, text, text, numeric, numeric, numeric, jsonb, numeric) does not exist in public schema.';
    END IF;

    IF v_sale_owner IS DISTINCT FROM v_sale_helper_owner THEN
        RAISE EXCEPTION 'Migration abort: Owner of complete_sale_transaction (%) does not match owner of complete_sale_transaction_before_expiry_batches (%)', v_sale_owner, v_sale_helper_owner;
    END IF;

    IF NOT has_function_privilege(v_sale_owner, v_sale_helper_oid, 'EXECUTE') THEN
        RAISE EXCEPTION 'Migration abort: Wrapper owner (%) lacks EXECUTE privilege on complete_sale_transaction_before_expiry_batches', v_sale_owner;
    END IF;

    -- 3. Verify trigger function owner matches generator owner
    SELECT pg_get_userbyid(p.proowner) INTO v_trg_owner
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'assign_purchase_bill_internal_number' AND oidvectortypes(p.proargtypes) = '';

    SELECT pg_get_userbyid(p.proowner) INTO v_gen_owner
    FROM pg_proc p
    JOIN pg_namespace n ON n.oid = p.pronamespace
    WHERE n.nspname = 'public' AND p.proname = 'generate_purchase_bill_internal_number' AND oidvectortypes(p.proargtypes) = 'uuid';

    IF v_gen_owner IS NULL THEN
        RAISE EXCEPTION 'Migration abort: Generator generate_purchase_bill_internal_number(uuid) does not exist in public schema.';
    END IF;

    IF v_trg_owner IS DISTINCT FROM v_gen_owner THEN
        RAISE EXCEPTION 'Migration abort: Owner of assign_purchase_bill_internal_number (%) does not match owner of generate_purchase_bill_internal_number (%)', v_trg_owner, v_gen_owner;
    END IF;
END $$;


-- 5. UPDATE complete_sale_transaction WITH GROUPED HOLD VALIDATION & EXACT BATCH FEFO COST CAPTURE
CREATE OR REPLACE FUNCTION public.complete_sale_transaction(
  p_business_id uuid,
  p_user_id uuid,
  p_customer_id uuid DEFAULT NULL,
  p_customer_name text DEFAULT 'Walk-in Customer',
  p_payment_method text DEFAULT 'CASH',
  p_subtotal numeric DEFAULT 0.00,
  p_discount numeric DEFAULT 0.00,
  p_total_amount numeric DEFAULT 0.00,
  p_items jsonb DEFAULT '[]'::jsonb,
  p_amount_paid numeric DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_result jsonb;
  v_sale_id uuid;
  v_invoice text;
  v_sale_item record;
  v_batch record;
  v_remaining numeric;
  v_take numeric;
  v_held_qty numeric;
  v_batch_held_qty numeric;
  v_batch_available numeric;
  v_physical_stock numeric;
  v_available_stock numeric;
  v_weighted_cost numeric;
  v_total_cost_sum numeric;
  v_total_qty_sum numeric;
  v_has_unknown_cost boolean;
  v_product_cost numeric;
  v_business_today date := timezone('Asia/Kolkata', now())::date;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Authentication required.'; END IF;

  -- 1. Validate aggregate available stock accounting for active supplier-return holds (grouping duplicate lines by product_id)
  FOR v_sale_item IN
    SELECT
      agg.product_id,
      agg.quantity
    FROM (
      SELECT
        (item.value->>'product_id')::uuid AS product_id,
        SUM(COALESCE((item.value->>'quantity')::numeric, 0)) AS quantity
      FROM jsonb_array_elements(
        CASE WHEN jsonb_typeof(p_items) = 'array' THEN p_items ELSE '[]'::jsonb END
      ) AS item(value)
      WHERE (item.value->>'product_id') IS NOT NULL
      GROUP BY (item.value->>'product_id')::uuid
    ) AS agg
  LOOP
    SELECT COALESCE(stock_quantity, 0) INTO v_physical_stock
    FROM public.products
    WHERE id = v_sale_item.product_id AND business_id = p_business_id
    FOR UPDATE;

    IF v_physical_stock IS NOT NULL THEN
      v_held_qty := public.get_product_active_return_holds(p_business_id, v_sale_item.product_id);
      v_available_stock := GREATEST(0.000, v_physical_stock - v_held_qty);

      IF v_sale_item.quantity > v_available_stock THEN
        RAISE EXCEPTION 'Insufficient available stock for product % (Physical: %, Held for return: %, Available: %).', v_sale_item.product_id, v_physical_stock, v_held_qty, v_available_stock;
      END IF;
    END IF;
  END LOOP;

  -- 2. Execute sale transaction with transaction-local mutation flag
  PERFORM set_config('app.expiry_batch_mutation', 'on', true);
  v_result := public.complete_sale_transaction_before_expiry_batches(
    p_business_id, p_user_id, p_customer_id, p_customer_name,
    p_payment_method, p_subtotal, p_discount, p_total_amount, p_items, p_amount_paid
  );
  PERFORM set_config('app.expiry_batch_mutation', '', true);

  v_sale_id := NULLIF(v_result->>'sale_id', '')::uuid;
  v_invoice := v_result->>'invoice_number';
  IF v_sale_id IS NULL THEN
    RAISE EXCEPTION 'Sale transaction did not return a sale ID; refusing to skip batch allocation.';
  END IF;

  -- 3. FEFO batch allocation & quantity-weighted sale item cost capture
  FOR v_sale_item IN
    SELECT si.id AS sale_item_id, si.product_id, si.quantity, p.name AS product_name, p.track_expiry, p.purchase_price AS product_purchase_price
    FROM public.sale_items AS si
    JOIN public.products AS p
      ON p.id = si.product_id AND p.business_id = p_business_id
    WHERE si.sale_id = v_sale_id
    ORDER BY si.product_id
  LOOP
    IF v_sale_item.track_expiry THEN
      v_remaining := v_sale_item.quantity;
      v_total_cost_sum := 0.00;
      v_total_qty_sum := 0.00;
      v_has_unknown_cost := FALSE;

      -- FEFO: earliest expiry first, skipping batch units reserved for supplier returns
      FOR v_batch IN
        SELECT pb.id, pb.expiry_date, pb.remaining_quantity, pb.landed_cost_per_unit
        FROM public.product_batches AS pb
        WHERE pb.business_id = p_business_id
          AND pb.product_id = v_sale_item.product_id
          AND pb.expiry_date >= v_business_today
          AND pb.remaining_quantity > 0
        ORDER BY pb.expiry_date ASC, pb.received_at ASC, pb.id ASC
        FOR UPDATE
      LOOP
        EXIT WHEN v_remaining <= 0;

        v_batch_held_qty := public.get_batch_active_return_holds(p_business_id, v_batch.id);
        v_batch_available := GREATEST(0.000, v_batch.remaining_quantity - v_batch_held_qty);

        v_take := LEAST(v_remaining, v_batch_available);
        IF v_take > 0 THEN
          UPDATE public.product_batches AS pb
          SET remaining_quantity = pb.remaining_quantity - v_take,
              updated_at = now()
          WHERE pb.id = v_batch.id
            AND pb.business_id = p_business_id
            AND pb.remaining_quantity >= v_take;
          IF NOT FOUND THEN
            RAISE EXCEPTION 'Batch changed during checkout; retry the sale.';
          END IF;

          INSERT INTO public.product_batch_movements (
            business_id, product_id, batch_id, movement_type, quantity_change,
            sale_id, sale_item_id, reference, notes, created_by
          ) VALUES (
            p_business_id, v_sale_item.product_id, v_batch.id, 'sale', -v_take,
            v_sale_id, v_sale_item.sale_item_id, v_invoice,
            'FEFO sale allocation', v_uid
          );

          -- Accumulate quantity-weighted cost from actual consumed batch landed cost
          IF v_batch.landed_cost_per_unit IS NOT NULL AND v_batch.landed_cost_per_unit >= 0 THEN
            v_total_cost_sum := v_total_cost_sum + (v_take * v_batch.landed_cost_per_unit);
            v_total_qty_sum := v_total_qty_sum + v_take;
          ELSE
            v_has_unknown_cost := TRUE;
          END IF;

          v_remaining := v_remaining - v_take;
        END IF;
      END LOOP;

      IF v_remaining > 0 THEN
        RAISE EXCEPTION 'Insufficient non-expired available batch stock for "%" (Unreserved missing quantity: %).',
          v_sale_item.product_name, v_remaining;
      END IF;

      -- Assign weighted cost if all consumed units have known cost; otherwise keep cost_price_at_sale NULL
      IF NOT v_has_unknown_cost AND v_total_qty_sum > 0 THEN
        v_weighted_cost := ROUND(v_total_cost_sum / v_total_qty_sum, 4);
        UPDATE public.sale_items
        SET cost_price_at_sale = v_weighted_cost
        WHERE id = v_sale_item.sale_item_id;
      ELSE
        UPDATE public.sale_items
        SET cost_price_at_sale = NULL
        WHERE id = v_sale_item.sale_item_id;
      END IF;
    ELSE
      -- Non-expiry product: capture authorized product purchase price at sale time, scoped to business
      SELECT purchase_price INTO v_product_cost
      FROM public.products
      WHERE id = v_sale_item.product_id AND business_id = p_business_id;

      IF v_product_cost IS NOT NULL AND v_product_cost >= 0 THEN
        UPDATE public.sale_items
        SET cost_price_at_sale = v_product_cost
        WHERE id = v_sale_item.sale_item_id;
      END IF;
    END IF;
  END LOOP;

  RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION public.complete_sale_transaction(uuid, uuid, uuid, text, text, numeric, numeric, numeric, jsonb, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_sale_transaction(uuid, uuid, uuid, text, text, numeric, numeric, numeric, jsonb, numeric) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
