-- TWEB Expiry & Batch Stock Management
-- REVIEW-ONLY DRAFT. DO NOT APPLY TO PRODUCTION WITHOUT REVIEW AND STAGING TESTS.
-- Integrates with current production function signatures inspected on 2026-10-27:
--   complete_sale_transaction(uuid, uuid, uuid, text, text, numeric, numeric, numeric, jsonb, numeric)
--   finalize_purchase_bill_stock(uuid, uuid, jsonb, uuid)
--   add_product_stock(uuid, uuid, numeric, text, text, text, numeric, date)
-- The original functions are renamed as private implementation helpers and callable only
-- by their owning SECURITY DEFINER wrappers. Validate grants/dependencies before applying.

BEGIN;

ALTER TABLE public.products
  ADD COLUMN IF NOT EXISTS track_expiry boolean NOT NULL DEFAULT false;

CREATE TABLE IF NOT EXISTS public.product_batches (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  batch_number text,
  manufacture_date date,
  expiry_date date NOT NULL,
  received_quantity numeric NOT NULL CHECK (received_quantity > 0),
  remaining_quantity numeric NOT NULL CHECK (remaining_quantity >= 0 AND remaining_quantity <= received_quantity),
  purchase_price numeric,
  source_type text NOT NULL CHECK (source_type IN ('opening_balance', 'purchase', 'manual_receipt')),
  purchase_bill_id uuid REFERENCES public.purchase_bills(id) ON DELETE RESTRICT,
  stock_movement_id uuid REFERENCES public.stock_movements(id) ON DELETE SET NULL,
  received_at timestamptz NOT NULL DEFAULT now(),
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now(),
  updated_at timestamptz NOT NULL DEFAULT now(),
  CONSTRAINT product_batches_manufacture_before_expiry
    CHECK (manufacture_date IS NULL OR manufacture_date <= expiry_date)
);

CREATE INDEX IF NOT EXISTS product_batches_business_product_expiry_idx
  ON public.product_batches (business_id, product_id, expiry_date, received_at)
  WHERE remaining_quantity > 0;

CREATE INDEX IF NOT EXISTS product_batches_purchase_bill_idx
  ON public.product_batches (business_id, purchase_bill_id)
  WHERE purchase_bill_id IS NOT NULL;

CREATE TABLE IF NOT EXISTS public.product_batch_movements (
  id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
  business_id uuid NOT NULL REFERENCES public.businesses(id) ON DELETE CASCADE,
  product_id uuid NOT NULL REFERENCES public.products(id) ON DELETE RESTRICT,
  batch_id uuid NOT NULL REFERENCES public.product_batches(id) ON DELETE RESTRICT,
  movement_type text NOT NULL CHECK (movement_type IN (
    'opening_balance', 'purchase_receipt', 'manual_receipt', 'sale', 'disposal', 'adjustment'
  )),
  quantity_change numeric NOT NULL CHECK (quantity_change <> 0),
  purchase_bill_id uuid REFERENCES public.purchase_bills(id) ON DELETE RESTRICT,
  stock_movement_id uuid REFERENCES public.stock_movements(id) ON DELETE SET NULL,
  sale_id uuid REFERENCES public.sales(id) ON DELETE RESTRICT,
  sale_item_id uuid REFERENCES public.sale_items(id) ON DELETE RESTRICT,
  reference text,
  notes text,
  created_by uuid,
  created_at timestamptz NOT NULL DEFAULT now()
);

CREATE INDEX IF NOT EXISTS product_batch_movements_batch_idx
  ON public.product_batch_movements (business_id, batch_id, created_at DESC);
CREATE INDEX IF NOT EXISTS product_batch_movements_sale_idx
  ON public.product_batch_movements (sale_id, sale_item_id)
  WHERE sale_id IS NOT NULL;

-- A confirmed bill containing expiry-tracked items cannot be edited or marked deleted
-- through direct table access. The normal UI guard is only a usability layer; this trigger
-- protects the batch ledger even if a caller bypasses the UI.
CREATE OR REPLACE FUNCTION public.guard_expiry_tracked_purchase_bill_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $$
BEGIN
  IF OLD.status = 'stock_added'
     AND (
       NEW.status IS DISTINCT FROM OLD.status
       OR NEW.items IS DISTINCT FROM OLD.items
       OR NEW.supplier_name IS DISTINCT FROM OLD.supplier_name
       OR NEW.invoice_no IS DISTINCT FROM OLD.invoice_no
       OR NEW.invoice_date IS DISTINCT FROM OLD.invoice_date
       OR NEW.allocation_method IS DISTINCT FROM OLD.allocation_method
       OR NEW.total_expenses IS DISTINCT FROM OLD.total_expenses
       OR NEW.total_amount IS DISTINCT FROM OLD.total_amount
       OR NEW.expenses IS DISTINCT FROM OLD.expenses
     )
     AND EXISTS (
       SELECT 1
       FROM jsonb_array_elements(
         CASE WHEN jsonb_typeof(OLD.items) = 'array' THEN OLD.items ELSE '[]'::jsonb END
       ) AS item(value)
       JOIN public.products AS p
         ON p.id = (item.value->>'product_id')::uuid
        AND p.business_id = OLD.business_id
       WHERE p.track_expiry
     ) THEN
    RAISE EXCEPTION 'Confirmed purchase bill contains expiry-tracked stock and cannot be edited or marked deleted without a batch-aware reconciliation workflow.';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS purchase_bills_expiry_batch_edit_guard ON public.purchase_bills;
CREATE TRIGGER purchase_bills_expiry_batch_edit_guard
BEFORE UPDATE ON public.purchase_bills
FOR EACH ROW EXECUTE FUNCTION public.guard_expiry_tracked_purchase_bill_update();

-- Database guards prevent direct product.stock_quantity edits and direct stock_movement writes
-- from silently diverging a tracked product's batch totals. Internal stock RPC wrappers set a
-- transaction-local marker only while their atomic stock movement operation is running.
CREATE OR REPLACE FUNCTION public.guard_expiry_tracked_product_update()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $$
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF COALESCE(NEW.track_expiry, false)
       AND current_user NOT IN ('postgres', 'service_role') THEN
      RAISE EXCEPTION 'Enable expiry tracking through set_product_expiry_tracking so opening stock can be assigned to a batch.';
    END IF;
    RETURN NEW;
  END IF;

  IF NEW.track_expiry IS DISTINCT FROM OLD.track_expiry
     AND current_user NOT IN ('postgres', 'service_role') THEN
    RAISE EXCEPTION 'Change expiry tracking through set_product_expiry_tracking.';
  END IF;

  IF COALESCE(OLD.track_expiry, false)
     AND NEW.stock_quantity IS DISTINCT FROM OLD.stock_quantity
     AND current_setting('app.expiry_batch_mutation', true) IS DISTINCT FROM 'on' THEN
    RAISE EXCEPTION 'Direct stock quantity edits are blocked for expiry-tracked products. Use batch receiving, checkout, disposal, or batch reconciliation.';
  END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS products_expiry_batch_guard ON public.products;
CREATE TRIGGER products_expiry_batch_guard
BEFORE INSERT OR UPDATE ON public.products
FOR EACH ROW EXECUTE FUNCTION public.guard_expiry_tracked_product_update();

CREATE OR REPLACE FUNCTION public.guard_expiry_tracked_stock_movement()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $$
DECLARE
  v_business_id uuid;
  v_product_id uuid;
  v_tracked boolean;
BEGIN
  IF TG_OP = 'DELETE' THEN
    v_business_id := OLD.business_id;
    v_product_id := OLD.product_id;
  ELSE
    v_business_id := NEW.business_id;
    v_product_id := NEW.product_id;
  END IF;

  SELECT p.track_expiry INTO v_tracked
  FROM public.products AS p
  WHERE p.id = v_product_id AND p.business_id = v_business_id;

  IF COALESCE(v_tracked, false)
     AND current_setting('app.expiry_batch_mutation', true) IS DISTINCT FROM 'on' THEN
    RAISE EXCEPTION 'Direct stock movement writes are blocked for expiry-tracked products. Use the approved batch-aware workflow.';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS stock_movements_expiry_batch_guard ON public.stock_movements;
CREATE TRIGGER stock_movements_expiry_batch_guard
BEFORE INSERT OR UPDATE OR DELETE ON public.stock_movements
FOR EACH ROW EXECUTE FUNCTION public.guard_expiry_tracked_stock_movement();

ALTER TABLE public.product_batches ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.product_batch_movements ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Active business members can view product batches" ON public.product_batches;
CREATE POLICY "Active business members can view product batches"
  ON public.product_batches FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.businesses AS b
      WHERE b.id = product_batches.business_id AND b.owner_id = (SELECT auth.uid())
    )
    OR EXISTS (
      SELECT 1 FROM public.business_members AS bm
      WHERE bm.business_id = product_batches.business_id
        AND bm.user_id = (SELECT auth.uid())
        AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
    )
  );

DROP POLICY IF EXISTS "Active business members can view product batch movements" ON public.product_batch_movements;
CREATE POLICY "Active business members can view product batch movements"
  ON public.product_batch_movements FOR SELECT TO authenticated
  USING (
    EXISTS (
      SELECT 1 FROM public.businesses AS b
      WHERE b.id = product_batch_movements.business_id AND b.owner_id = (SELECT auth.uid())
    )
    OR EXISTS (
      SELECT 1 FROM public.business_members AS bm
      WHERE bm.business_id = product_batch_movements.business_id
        AND bm.user_id = (SELECT auth.uid())
        AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
    )
  );

-- Do not expose purchase cost through direct batch table reads. Mutations are RPC-only.
REVOKE ALL ON TABLE public.product_batches FROM PUBLIC, anon, authenticated;
REVOKE ALL ON TABLE public.product_batch_movements FROM PUBLIC, anon, authenticated;
GRANT SELECT (
  id, business_id, product_id, batch_number, manufacture_date, expiry_date,
  received_quantity, remaining_quantity, source_type, purchase_bill_id,
  stock_movement_id, received_at, created_by, created_at, updated_at
) ON public.product_batches TO authenticated;
GRANT SELECT (
  id, business_id, product_id, batch_id, movement_type, quantity_change,
  purchase_bill_id, stock_movement_id, sale_id, sale_item_id,
  reference, notes, created_by, created_at
) ON public.product_batch_movements TO authenticated;
GRANT SELECT (id, business_id, name, category, unit, track_expiry) ON public.products TO authenticated;

-- Updated get_business_products RPC returning track_expiry column
DROP FUNCTION IF EXISTS public.get_business_products(UUID);

CREATE FUNCTION public.get_business_products(
    p_business_id UUID
)
RETURNS TABLE (
    id UUID,
    business_id UUID,
    name TEXT,
    barcode TEXT,
    category TEXT,
    category_id UUID,
    brand TEXT,
    description TEXT,
    image_path TEXT,
    unit TEXT,
    purchase_price NUMERIC,
    selling_price NUMERIC,
    mrp NUMERIC,
    stock_quantity NUMERIC,
    minimum_stock NUMERIC,
    track_expiry BOOLEAN,
    created_at TIMESTAMP WITH TIME ZONE,
    updated_at TIMESTAMP WITH TIME ZONE
)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_role TEXT;
    v_perms JSONB;
    v_is_admin BOOLEAN := FALSE;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_business_id IS NULL THEN
        RAISE EXCEPTION 'Business ID is required.';
    END IF;

    -- 1. Verify active membership or business registrant/administrator status in p_business_id
    SELECT role, permissions INTO v_role, v_perms
    FROM public.business_members
    WHERE business_id = p_business_id
      AND user_id = v_caller_uid
      AND (status IS NULL OR lower(btrim(status)) = 'active');

    IF NOT FOUND THEN
        IF NOT EXISTS (SELECT 1 FROM public.businesses WHERE id = p_business_id AND owner_id = v_caller_uid) THEN
            RAISE EXCEPTION 'Access denied: You are not a member of this business.';
        END IF;
        v_role := 'owner';
    END IF;

    -- 2. Check if user is the business administrator (Registrant / Owner or Admin role)
    IF EXISTS (SELECT 1 FROM public.businesses WHERE id = p_business_id AND owner_id = v_caller_uid) THEN
        v_is_admin := TRUE;
    ELSE
        v_role := lower(btrim(COALESCE(v_role, '')));
        IF v_role = 'owner' OR v_role = 'admin' THEN
            v_is_admin := TRUE;
        END IF;
    END IF;

    -- 3. Return products with purchase_price masked to NULL if caller is not the business administrator
    RETURN QUERY
    SELECT
        p.id,
        p.business_id,
        p.name::TEXT,
        p.barcode::TEXT,
        p.category::TEXT,
        p.category_id,
        p.brand::TEXT,
        p.description::TEXT,
        p.image_path::TEXT,
        p.unit::TEXT,
        CASE WHEN v_is_admin THEN p.purchase_price::NUMERIC ELSE NULL END AS purchase_price,
        p.selling_price::NUMERIC,
        p.mrp::NUMERIC,
        p.stock_quantity::NUMERIC,
        p.minimum_stock::NUMERIC,
        COALESCE(p.track_expiry, false) AS track_expiry,
        p.created_at,
        p.updated_at
    FROM public.products p
    WHERE p.business_id = p_business_id
    ORDER BY p.name ASC;
END;
$$;

REVOKE ALL ON FUNCTION public.get_business_products(UUID) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.get_business_products(UUID) TO authenticated, service_role;

-- Owner/Admin enable/disable and optional opening stock batch.
CREATE OR REPLACE FUNCTION public.set_product_expiry_tracking(
  p_business_id uuid,
  p_product_id uuid,
  p_enabled boolean,
  p_batch_number text DEFAULT NULL,
  p_expiry_date date DEFAULT NULL,
  p_manufacture_date date DEFAULT NULL
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_product public.products%ROWTYPE;
  v_batch_id uuid;
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required.';
  END IF;
  IF p_business_id IS NULL OR p_product_id IS NULL OR p_enabled IS NULL THEN
    RAISE EXCEPTION 'Business, product, and enabled state are required.';
  END IF;
  IF NOT (
    EXISTS (SELECT 1 FROM public.businesses AS b WHERE b.id = p_business_id AND b.owner_id = v_uid)
    OR EXISTS (
      SELECT 1 FROM public.business_members AS bm
      WHERE bm.business_id = p_business_id AND bm.user_id = v_uid
        AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
        AND lower(btrim(bm.role)) IN ('owner', 'admin')
    )
  ) THEN
    RAISE EXCEPTION 'Access denied: Owner or Admin authorization required.';
  END IF;

  SELECT p.* INTO v_product
  FROM public.products AS p
  WHERE p.id = p_product_id AND p.business_id = p_business_id
  FOR UPDATE;
  IF NOT FOUND THEN
    RAISE EXCEPTION 'Product not found in the selected business.';
  END IF;

  IF p_enabled THEN
    IF v_product.track_expiry THEN
      RETURN jsonb_build_object('success', true, 'already_enabled', true, 'product_id', p_product_id);
    END IF;
    IF COALESCE(v_product.stock_quantity, 0) > 0 THEN
      IF p_expiry_date IS NULL THEN
        RAISE EXCEPTION 'An opening-batch expiry date is required because this product already has stock.';
      END IF;
      IF p_manufacture_date IS NOT NULL AND p_manufacture_date > p_expiry_date THEN
        RAISE EXCEPTION 'Manufacture date cannot be after expiry date.';
      END IF;
      INSERT INTO public.product_batches (
        business_id, product_id, batch_number, manufacture_date, expiry_date,
        received_quantity, remaining_quantity, purchase_price, source_type,
        received_at, created_by
      ) VALUES (
        p_business_id, p_product_id, NULLIF(btrim(p_batch_number), ''),
        p_manufacture_date, p_expiry_date, v_product.stock_quantity,
        v_product.stock_quantity, v_product.purchase_price, 'opening_balance',
        now(), v_uid
      ) RETURNING id INTO v_batch_id;

      INSERT INTO public.product_batch_movements (
        business_id, product_id, batch_id, movement_type, quantity_change,
        reference, notes, created_by
      ) VALUES (
        p_business_id, p_product_id, v_batch_id, 'opening_balance',
        v_product.stock_quantity, 'Opening stock reconciliation',
        'Existing aggregate stock assigned to an opening expiry batch; product stock was not changed.', v_uid
      );
    END IF;
    UPDATE public.products AS p SET track_expiry = true, updated_at = now()
    WHERE p.id = p_product_id AND p.business_id = p_business_id;
    RETURN jsonb_build_object('success', true, 'track_expiry', true, 'product_id', p_product_id, 'opening_batch_id', v_batch_id);
  END IF;

  IF EXISTS (
    SELECT 1 FROM public.product_batches AS pb
    WHERE pb.business_id = p_business_id AND pb.product_id = p_product_id
      AND pb.remaining_quantity > 0
  ) THEN
    RAISE EXCEPTION 'Cannot disable expiry tracking while batches have remaining stock. Sell, dispose, or reconcile remaining batches first.';
  END IF;

  UPDATE public.products AS p SET track_expiry = false, updated_at = now()
  WHERE p.id = p_product_id AND p.business_id = p_business_id;
  RETURN jsonb_build_object('success', true, 'track_expiry', false, 'product_id', p_product_id);
END;
$$;

REVOKE ALL ON FUNCTION public.set_product_expiry_tracking(uuid, uuid, boolean, text, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.set_product_expiry_tracking(uuid, uuid, boolean, text, date, date) TO authenticated;

-- Audited disposal. Product row is locked before the batch row to match checkout lock order.
CREATE OR REPLACE FUNCTION public.dispose_product_batch(
  p_business_id uuid,
  p_batch_id uuid,
  p_quantity numeric,
  p_reason text
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_product_id uuid;
  v_product_name text;
  v_current_stock numeric;
  v_batch public.product_batches%ROWTYPE;
  v_stock_movement_id uuid;
  v_reason text := NULLIF(btrim(p_reason), '');
  v_business_today date := timezone('Asia/Kolkata', now())::date;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Authentication required.'; END IF;
  IF p_quantity IS NULL OR p_quantity <= 0 THEN RAISE EXCEPTION 'Disposal quantity must be greater than zero.'; END IF;
  IF v_reason IS NULL THEN RAISE EXCEPTION 'A disposal reason is required.'; END IF;
  IF NOT (
    EXISTS (SELECT 1 FROM public.businesses AS b WHERE b.id = p_business_id AND b.owner_id = v_uid)
    OR EXISTS (
      SELECT 1 FROM public.business_members AS bm
      WHERE bm.business_id = p_business_id AND bm.user_id = v_uid
        AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
        AND lower(btrim(bm.role)) IN ('owner', 'admin')
    )
  ) THEN RAISE EXCEPTION 'Access denied: Owner or Admin authorization required.'; END IF;

  SELECT pb.product_id INTO v_product_id
  FROM public.product_batches AS pb
  WHERE pb.id = p_batch_id AND pb.business_id = p_business_id;
  IF NOT FOUND THEN RAISE EXCEPTION 'Batch not found in the selected business.'; END IF;

  SELECT p.name, p.stock_quantity INTO v_product_name, v_current_stock
  FROM public.products AS p
  WHERE p.id = v_product_id AND p.business_id = p_business_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Product not found in the selected business.'; END IF;

  SELECT pb.* INTO v_batch
  FROM public.product_batches AS pb
  WHERE pb.id = p_batch_id AND pb.business_id = p_business_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Batch not found.'; END IF;
  IF p_quantity > v_batch.remaining_quantity THEN
    RAISE EXCEPTION 'Disposal quantity (%) exceeds batch remaining quantity (%).', p_quantity, v_batch.remaining_quantity;
  END IF;
  IF p_quantity > COALESCE(v_current_stock, 0) THEN
    RAISE EXCEPTION 'Disposal quantity exceeds aggregate product stock. Reconcile inventory first.';
  END IF;

  UPDATE public.product_batches AS pb
  SET remaining_quantity = pb.remaining_quantity - p_quantity, updated_at = now()
  WHERE pb.id = p_batch_id AND pb.business_id = p_business_id;

  PERFORM set_config('app.expiry_batch_mutation', 'on', true);
  INSERT INTO public.stock_movements (
    business_id, product_id, quantity_change, movement_type, notes,
    created_by, reference, movement_date
  ) VALUES (
    p_business_id, v_product_id, -p_quantity, 'damage',
    'Expiry/stock disposal: ' || v_reason, v_uid,
    'BATCH:' || p_batch_id::text, v_business_today
  ) RETURNING id INTO v_stock_movement_id;
  PERFORM set_config('app.expiry_batch_mutation', '', true);

  INSERT INTO public.product_batch_movements (
    business_id, product_id, batch_id, movement_type, quantity_change,
    stock_movement_id, reference, notes, created_by
  ) VALUES (
    p_business_id, v_product_id, p_batch_id, 'disposal', -p_quantity,
    v_stock_movement_id, 'BATCH:' || p_batch_id::text, v_reason, v_uid
  );

  RETURN jsonb_build_object(
    'success', true, 'batch_id', p_batch_id, 'product_id', v_product_id,
    'disposed_quantity', p_quantity, 'stock_movement_id', v_stock_movement_id
  );
END;
$$;

REVOKE ALL ON FUNCTION public.dispose_product_batch(uuid, uuid, numeric, text) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.dispose_product_batch(uuid, uuid, numeric, text) TO authenticated;

-- Physical stock checks can still reconcile ordinary products. For tracked products, reject
-- an aggregate-only adjustment and require batch-by-batch reconciliation instead.
ALTER FUNCTION public.apply_stock_check_adjustments(uuid)
  RENAME TO apply_stock_check_adjustments_before_expiry_batches;
REVOKE ALL ON FUNCTION public.apply_stock_check_adjustments_before_expiry_batches(uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.apply_stock_check_adjustments(p_stock_check_id uuid)
RETURNS void
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $$
BEGIN
  PERFORM set_config('app.expiry_batch_mutation', 'on', true);
  PERFORM public.apply_stock_check_adjustments_before_expiry_batches(p_stock_check_id);
  PERFORM set_config('app.expiry_batch_mutation', '', true);

  IF EXISTS (
    SELECT 1
    FROM public.stock_checks AS sc
    JOIN public.stock_check_items AS sci
      ON sci.stock_check_id = sc.id AND sci.business_id = sc.business_id
    JOIN public.products AS p
      ON p.id = sci.product_id AND p.business_id = sc.business_id
    WHERE sc.id = p_stock_check_id
      AND p.track_expiry
      AND sci.physical_stock IS DISTINCT FROM sci.system_stock
  ) THEN
    RAISE EXCEPTION 'Stock check adjustment rolled back: expiry-tracked products must be reconciled by batch in Expiry & Batches.';
  END IF;
END;
$$;
REVOKE ALL ON FUNCTION public.apply_stock_check_adjustments(uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.apply_stock_check_adjustments(uuid) TO authenticated;

-- Wrap manual stock addition so expiry-tracked products always receive a batch record.
ALTER FUNCTION public.add_product_stock(uuid, uuid, numeric, text, text, text, numeric, date)
  RENAME TO add_product_stock_before_expiry_batches;
REVOKE ALL ON FUNCTION public.add_product_stock_before_expiry_batches(uuid, uuid, numeric, text, text, text, numeric, date) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.add_product_stock(
  p_business_id uuid,
  p_product_id uuid,
  p_quantity numeric,
  p_supplier text DEFAULT NULL,
  p_reference text DEFAULT NULL,
  p_notes text DEFAULT NULL,
  p_purchase_price numeric DEFAULT NULL,
  p_movement_date date DEFAULT CURRENT_DATE,
  p_batch_number text DEFAULT NULL,
  p_expiry_date date DEFAULT NULL,
  p_manufacture_date date DEFAULT NULL
)
RETURNS TABLE(product_id uuid, stock_quantity numeric, movement_id uuid)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $$
DECLARE
  v_track_expiry boolean;
  v_result record;
  v_batch_id uuid;
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Authentication required.'; END IF;
  SELECT p.track_expiry INTO v_track_expiry
  FROM public.products AS p
  WHERE p.id = p_product_id AND p.business_id = p_business_id
  FOR UPDATE;
  IF NOT FOUND THEN RAISE EXCEPTION 'Product not found in the selected business.'; END IF;
  IF v_track_expiry AND p_expiry_date IS NULL THEN
    RAISE EXCEPTION 'Expiry date is required for this product. Enter batch details before adding stock.';
  END IF;
  IF p_expiry_date IS NOT NULL AND p_manufacture_date IS NOT NULL AND p_manufacture_date > p_expiry_date THEN
    RAISE EXCEPTION 'Manufacture date cannot be after expiry date.';
  END IF;

  PERFORM set_config('app.expiry_batch_mutation', 'on', true);
  SELECT * INTO v_result
  FROM public.add_product_stock_before_expiry_batches(
    p_business_id, p_product_id, p_quantity, p_supplier, p_reference,
    p_notes, p_purchase_price, p_movement_date
  );
  PERFORM set_config('app.expiry_batch_mutation', '', true);

  IF v_track_expiry THEN
    INSERT INTO public.product_batches (
      business_id, product_id, batch_number, manufacture_date, expiry_date,
      received_quantity, remaining_quantity, purchase_price, source_type,
      stock_movement_id, received_at, created_by
    ) VALUES (
      p_business_id, p_product_id, NULLIF(btrim(p_batch_number), ''),
      p_manufacture_date, p_expiry_date, p_quantity, p_quantity,
      p_purchase_price, 'manual_receipt', v_result.movement_id, now(), v_uid
    ) RETURNING id INTO v_batch_id;

    INSERT INTO public.product_batch_movements (
      business_id, product_id, batch_id, movement_type, quantity_change,
      stock_movement_id, reference, notes, created_by
    ) VALUES (
      p_business_id, p_product_id, v_batch_id, 'manual_receipt', p_quantity,
      v_result.movement_id, p_reference, COALESCE(NULLIF(btrim(p_notes), ''), 'Manual stock receipt'), v_uid
    );
  END IF;

  RETURN QUERY SELECT v_result.product_id, v_result.stock_quantity, v_result.movement_id;
END;
$$;

REVOKE ALL ON FUNCTION public.add_product_stock(uuid, uuid, numeric, text, text, text, numeric, date, text, date, date) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.add_product_stock(uuid, uuid, numeric, text, text, text, numeric, date, text, date, date) TO authenticated;

-- Wrap purchase finalization: add batches in the same transaction that increases aggregate stock.
ALTER FUNCTION public.finalize_purchase_bill_stock(uuid, uuid, jsonb, uuid)
  RENAME TO finalize_purchase_bill_stock_before_expiry_batches;
REVOKE ALL ON FUNCTION public.finalize_purchase_bill_stock_before_expiry_batches(uuid, uuid, jsonb, uuid) FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.finalize_purchase_bill_stock(
  p_business_id uuid,
  p_bill_id uuid,
  p_product_updates jsonb,
  p_idempotency_key uuid
)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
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

    IF v_track_expiry THEN
      SELECT entries.value INTO v_update_entry
      FROM jsonb_array_elements(p_product_updates) AS entries(value)
      WHERE (entries.value->>'product_id')::uuid = v_product_id;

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
        received_quantity, remaining_quantity, purchase_price, source_type,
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
GRANT EXECUTE ON FUNCTION public.finalize_purchase_bill_stock(uuid, uuid, jsonb, uuid) TO authenticated;

-- Wrap checkout. Legacy checkout is run inside the same transaction; any batch failure raises
-- an exception and rolls back the inserted sale, sale items, stock movements, and payment state.
ALTER FUNCTION public.complete_sale_transaction(uuid, uuid, uuid, text, text, numeric, numeric, numeric, jsonb, numeric)
  RENAME TO complete_sale_transaction_before_expiry_batches;
REVOKE ALL ON FUNCTION public.complete_sale_transaction_before_expiry_batches(uuid, uuid, uuid, text, text, numeric, numeric, numeric, jsonb, numeric) FROM PUBLIC, anon, authenticated;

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
SET search_path TO ''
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
  v_business_today date := timezone('Asia/Kolkata', now())::date;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Authentication required.'; END IF;

  -- Existing sale transaction performs subscription, permissions, price/quantity validation,
  -- invoice creation, and aggregate stock movements. It is nested in this same transaction.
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

  FOR v_sale_item IN
    SELECT si.id AS sale_item_id, si.product_id, si.quantity, p.name AS product_name, p.track_expiry
    FROM public.sale_items AS si
    JOIN public.products AS p
      ON p.id = si.product_id AND p.business_id = p_business_id
    WHERE si.sale_id = v_sale_id
    ORDER BY si.product_id
  LOOP
    IF v_sale_item.track_expiry THEN
      v_remaining := v_sale_item.quantity;

      -- FEFO: earliest expiry first; expiry date itself remains sellable.
      FOR v_batch IN
        SELECT pb.id, pb.expiry_date, pb.remaining_quantity
        FROM public.product_batches AS pb
        WHERE pb.business_id = p_business_id
          AND pb.product_id = v_sale_item.product_id
          AND pb.expiry_date >= v_business_today
          AND pb.remaining_quantity > 0
        ORDER BY pb.expiry_date ASC, pb.received_at ASC, pb.id ASC
        FOR UPDATE
      LOOP
        EXIT WHEN v_remaining <= 0;
        v_take := LEAST(v_remaining, v_batch.remaining_quantity);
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
          v_remaining := v_remaining - v_take;
        END IF;
      END LOOP;

      IF v_remaining > 0 THEN
        RAISE EXCEPTION 'Insufficient non-expired batch stock for "%". Missing quantity: %.',
          v_sale_item.product_name, v_remaining;
      END IF;
    END IF;
  END LOOP;

  RETURN v_result;
END;
$$;

REVOKE ALL ON FUNCTION public.complete_sale_transaction(uuid, uuid, uuid, text, text, numeric, numeric, numeric, jsonb, numeric) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.complete_sale_transaction(uuid, uuid, uuid, text, text, numeric, numeric, numeric, jsonb, numeric) TO authenticated;

-- Make sure every wrapper's SECURITY DEFINER owner retains access to its legacy implementation.
-- The migration deliberately does not apply itself; run lint/security advisors and staging tests first.

-- Prevent direct edits/deletes of sale items after FEFO allocations exist. The existing
-- direct UPDATE/DELETE policies on sale_items must not let invoices drift away from the
-- batch audit ledger. A future audited sale-void workflow can reverse these allocations.
CREATE OR REPLACE FUNCTION public.guard_expiry_allocated_sale_item_mutation()
RETURNS trigger
LANGUAGE plpgsql
SECURITY INVOKER
SET search_path TO ''
AS $$
DECLARE
  v_sale_item_id uuid;
BEGIN
  v_sale_item_id := OLD.id;
  IF EXISTS (
    SELECT 1
    FROM public.product_batch_movements AS pbm
    WHERE pbm.sale_item_id = v_sale_item_id
      AND pbm.movement_type = 'sale'
  ) THEN
    RAISE EXCEPTION 'This sale item has expiry-batch allocations and cannot be edited or deleted directly. Use an audited sale-void workflow.';
  END IF;
  IF TG_OP = 'DELETE' THEN RETURN OLD; END IF;
  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS sale_items_expiry_allocation_guard ON public.sale_items;
CREATE TRIGGER sale_items_expiry_allocation_guard
BEFORE UPDATE OR DELETE ON public.sale_items
FOR EACH ROW EXECUTE FUNCTION public.guard_expiry_allocated_sale_item_mutation();

-- The existing delete_sale_and_restore_stock RPC directly changes products.stock_quantity
-- and deletes the sale rows. That is unsafe for a tracked sale. Preserve its existing behavior
-- for sales without expiry tracking, but reject tracked sales until an audited batch-aware
-- void/return workflow is explicitly implemented.
ALTER FUNCTION public.delete_sale_and_restore_stock(uuid)
  RENAME TO delete_sale_and_restore_stock_before_expiry_batches;
REVOKE ALL ON FUNCTION public.delete_sale_and_restore_stock(uuid)
  FROM PUBLIC, anon, authenticated;

CREATE OR REPLACE FUNCTION public.delete_sale_and_restore_stock(p_sale_id uuid)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO ''
AS $$
DECLARE
  v_uid uuid := auth.uid();
  v_has_tracked boolean;
  v_res jsonb;
BEGIN
  IF v_uid IS NULL THEN RAISE EXCEPTION 'Authentication required.'; END IF;

  SELECT EXISTS (
    SELECT 1
    FROM public.sale_items AS si
    JOIN public.products AS p ON p.id = si.product_id
    WHERE si.sale_id = p_sale_id AND p.track_expiry
  ) INTO v_has_tracked;

  IF v_has_tracked THEN
    RAISE EXCEPTION 'Cannot void or delete sales containing expiry-tracked batches directly. Use an audited batch-aware void/return workflow.';
  END IF;

  BEGIN
    PERFORM set_config('app.expiry_batch_mutation', 'on', true);
    v_res := public.delete_sale_and_restore_stock_before_expiry_batches(p_sale_id);
    PERFORM set_config('app.expiry_batch_mutation', '', true);
    RETURN v_res;
  EXCEPTION WHEN OTHERS THEN
    PERFORM set_config('app.expiry_batch_mutation', '', true);
    RAISE;
  END;
END;
$$;

REVOKE ALL ON FUNCTION public.delete_sale_and_restore_stock(p_sale_id uuid) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.delete_sale_and_restore_stock(p_sale_id uuid) TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
