-- ============================================================================
-- REVIEW-ONLY MIGRATION 028: BUSINESS ADMINISTRATOR PRICING & STORAGE SECURITY
-- ============================================================================
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT APPROVAL.
-- ============================================================================

BEGIN;

-- 1. SECURE GET_BUSINESS_PRODUCTS RPC FUNCTION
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
    SELECT bm.role, bm.permissions INTO v_role, v_perms
    FROM public.business_members bm
    WHERE bm.business_id = p_business_id
      AND bm.user_id = v_caller_uid
      AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active');

    IF NOT FOUND THEN
        IF NOT EXISTS (SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_caller_uid) THEN
            RAISE EXCEPTION 'Access denied: You are not a member of this business.';
        END IF;
        v_role := 'owner';
    END IF;

    -- 2. Check if user is the business administrator (Registrant / Owner or Admin role)
    IF EXISTS (SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_caller_uid) THEN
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

-- 2. SECURE ADD_PRODUCT_STOCK RPC (Restricts purchase_price modifications to Business Administrator)
CREATE OR REPLACE FUNCTION public.add_product_stock(
    p_business_id UUID,
    p_product_id UUID,
    p_quantity NUMERIC,
    p_supplier TEXT DEFAULT NULL,
    p_reference TEXT DEFAULT NULL,
    p_notes TEXT DEFAULT NULL,
    p_purchase_price NUMERIC DEFAULT NULL,
    p_movement_date DATE DEFAULT CURRENT_DATE
)
RETURNS TABLE(product_id UUID, stock_quantity NUMERIC, movement_id UUID)
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_user_id UUID := auth.uid();
    v_new_stock NUMERIC;
    v_movement_id UUID;
    v_is_admin BOOLEAN := FALSE;
BEGIN
    IF v_user_id IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    IF p_quantity IS NULL OR p_quantity <= 0 THEN
        RAISE EXCEPTION 'Quantity to add must be greater than zero.';
    END IF;

    IF p_purchase_price IS NOT NULL AND p_purchase_price < 0 THEN
        RAISE EXCEPTION 'Purchase price cannot be negative.';
    END IF;

    IF p_movement_date IS NULL THEN
        RAISE EXCEPTION 'Movement date is required.';
    END IF;

    -- Authorize staff / member access
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b
        WHERE b.id = p_business_id AND b.owner_id = v_user_id
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_user_id
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
          AND lower(btrim(bm.role)) IN ('owner', 'admin', 'staff', 'manager', 'stockkeeper')
    ) THEN
        RAISE EXCEPTION 'You are not authorized to add stock for this business.';
    END IF;

    -- Check if user is the business administrator (Registrant / Owner or Admin)
    IF EXISTS (
        SELECT 1 FROM public.businesses b
        WHERE b.id = p_business_id AND b.owner_id = v_user_id
    ) OR EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_user_id
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
          AND lower(btrim(bm.role)) IN ('owner', 'admin')
    ) THEN
        v_is_admin := TRUE;
    END IF;

    -- Explicitly reject purchase_price modification attempts by non-administrator
    IF NOT v_is_admin AND p_purchase_price IS NOT NULL THEN
        RAISE EXCEPTION 'Access denied: Only the Business Administrator can set or update purchase price when adding stock.';
    END IF;

    -- Lock product row FOR UPDATE
    PERFORM 1
    FROM public.products p
    WHERE p.id = p_product_id AND p.business_id = p_business_id
    FOR UPDATE;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Product not found in the selected business.';
    END IF;

    -- Update purchase_price on product ONLY if caller is Administrator and price provided
    IF v_is_admin AND p_purchase_price IS NOT NULL THEN
        UPDATE public.products p
           SET purchase_price = p_purchase_price,
               updated_at = NOW()
         WHERE p.id = p_product_id AND p.business_id = p_business_id;
    END IF;

    -- Record stock movement (AFTER INSERT trigger updates stock_quantity)
    INSERT INTO public.stock_movements (
        business_id, product_id, quantity_change, movement_type,
        supplier, reference, notes, created_by, purchase_price,
        movement_date
    )
    VALUES (
        p_business_id,
        p_product_id,
        p_quantity,
        'purchase',
        NULLIF(BTRIM(p_supplier), ''),
        NULLIF(BTRIM(p_reference), ''),
        NULLIF(BTRIM(p_notes), ''),
        v_user_id,
        CASE WHEN v_is_admin THEN p_purchase_price ELSE NULL END,
        p_movement_date
    )
    RETURNING id INTO v_movement_id;

    SELECT p.stock_quantity::NUMERIC
      INTO v_new_stock
      FROM public.products p
     WHERE p.id = p_product_id AND p.business_id = p_business_id;

    RETURN QUERY SELECT p_product_id, v_new_stock, v_movement_id;
END;
$$;

REVOKE ALL ON FUNCTION public.add_product_stock(UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, NUMERIC, DATE) FROM PUBLIC, anon, authenticated, service_role;
GRANT EXECUTE ON FUNCTION public.add_product_stock(UUID, UUID, NUMERIC, TEXT, TEXT, TEXT, NUMERIC, DATE) TO authenticated, service_role;

-- 3. COLUMN-LEVEL PRIVILEGE RESTRICTION ON public.products
-- Revoke table-wide privileges from PUBLIC, anon, and authenticated
REVOKE ALL ON public.products FROM PUBLIC, anon, authenticated;

-- Grant column-level SELECT on non-sensitive operational product columns only (purchase_price excluded!)
GRANT SELECT (
    id,
    business_id,
    name,
    barcode,
    category,
    category_id,
    brand,
    description,
    image_path,
    unit,
    selling_price,
    mrp,
    stock_quantity,
    minimum_stock,
    track_expiry,
    created_at,
    updated_at
) ON public.products TO authenticated;

-- Grant column-level INSERT on non-sensitive operational product columns only (purchase_price & stock_quantity excluded!)
GRANT INSERT (
    id,
    business_id,
    name,
    barcode,
    category,
    category_id,
    brand,
    description,
    image_path,
    unit,
    selling_price,
    mrp,
    minimum_stock,
    track_expiry,
    created_at,
    updated_at
) ON public.products TO authenticated;

-- Grant column-level UPDATE on non-sensitive operational product columns only (purchase_price & stock_quantity excluded!)
GRANT UPDATE (
    id,
    business_id,
    name,
    barcode,
    category,
    category_id,
    brand,
    description,
    image_path,
    unit,
    selling_price,
    mrp,
    minimum_stock,
    track_expiry,
    updated_at
) ON public.products TO authenticated;

-- Grant DELETE privilege on products to authenticated
GRANT DELETE ON public.products TO authenticated;

-- 4. COLUMN-LEVEL PRIVILEGE RESTRICTION ON public.stock_movements
-- Revoke direct DML privileges on stock_movements from PUBLIC, anon, and authenticated
REVOKE ALL ON public.stock_movements FROM PUBLIC, anon, authenticated;

-- Grant column-level SELECT on non-sensitive stock_movements columns only (purchase_price excluded!)
GRANT SELECT (
    id,
    business_id,
    product_id,
    quantity_change,
    movement_type,
    supplier,
    reference,
    notes,
    created_by,
    movement_date,
    created_at
) ON public.stock_movements TO authenticated;

-- 5. RLS HARDENING FOR PURCHASE BILLS, PAYMENTS, DOCUMENTS, ITEMS, AND EXPENSES
ALTER TABLE public.purchase_bills ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_payments ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_documents ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.purchase_items ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.expenses ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Active business members can view purchase bills" ON public.purchase_bills;
DROP POLICY IF EXISTS "Administrator only for purchase bills" ON public.purchase_bills;
DROP POLICY IF EXISTS "Authorized inventory roles for purchase bills" ON public.purchase_bills;
CREATE POLICY "Authorized inventory roles for purchase bills" ON public.purchase_bills
    FOR ALL TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.businesses b
            WHERE b.id = purchase_bills.business_id AND b.owner_id = auth.uid()
        ) OR EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = purchase_bills.business_id
              AND bm.user_id = auth.uid()
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
              AND lower(btrim(bm.role)) IN ('owner', 'admin', 'stockkeeper', 'manager')
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.businesses b
            WHERE b.id = purchase_bills.business_id AND b.owner_id = auth.uid()
        ) OR EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = purchase_bills.business_id
              AND bm.user_id = auth.uid()
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
              AND lower(btrim(bm.role)) IN ('owner', 'admin', 'stockkeeper', 'manager')
        )
    );

DROP POLICY IF EXISTS "Active business members can view purchase payments" ON public.purchase_payments;
DROP POLICY IF EXISTS "Administrator only for purchase payments" ON public.purchase_payments;
CREATE POLICY "Administrator only for purchase payments" ON public.purchase_payments
    FOR ALL TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.businesses b
            WHERE b.id = purchase_payments.business_id AND b.owner_id = auth.uid()
        ) OR EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = purchase_payments.business_id
              AND bm.user_id = auth.uid()
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
              AND lower(btrim(bm.role)) IN ('owner', 'admin')
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.businesses b
            WHERE b.id = purchase_payments.business_id AND b.owner_id = auth.uid()
        ) OR EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = purchase_payments.business_id
              AND bm.user_id = auth.uid()
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
              AND lower(btrim(bm.role)) IN ('owner', 'admin')
        )
    );

DROP POLICY IF EXISTS "Auth purchase_documents" ON public.purchase_documents;
DROP POLICY IF EXISTS "Administrator only for purchase documents" ON public.purchase_documents;
DROP POLICY IF EXISTS "Authorized inventory roles for purchase documents" ON public.purchase_documents;
CREATE POLICY "Authorized inventory roles for purchase documents" ON public.purchase_documents
    FOR ALL TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.businesses b
            WHERE b.id = purchase_documents.business_id AND b.owner_id = auth.uid()
        ) OR EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = purchase_documents.business_id
              AND bm.user_id = auth.uid()
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
              AND lower(btrim(bm.role)) IN ('owner', 'admin', 'stockkeeper', 'manager')
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.businesses b
            WHERE b.id = purchase_documents.business_id AND b.owner_id = auth.uid()
        ) OR EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = purchase_documents.business_id
              AND bm.user_id = auth.uid()
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
              AND lower(btrim(bm.role)) IN ('owner', 'admin', 'stockkeeper', 'manager')
        )
    );

DROP POLICY IF EXISTS "Auth purchase_items" ON public.purchase_items;
DROP POLICY IF EXISTS "Administrator only for purchase items" ON public.purchase_items;
DROP POLICY IF EXISTS "Authorized inventory roles for purchase items" ON public.purchase_items;
CREATE POLICY "Authorized inventory roles for purchase items" ON public.purchase_items
    FOR ALL TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.purchase_documents pd
            WHERE pd.id = purchase_items.purchase_document_id
              AND (
                  EXISTS (SELECT 1 FROM public.businesses b WHERE b.id = pd.business_id AND b.owner_id = auth.uid())
                  OR EXISTS (
                      SELECT 1 FROM public.business_members bm
                      WHERE bm.business_id = pd.business_id
                        AND bm.user_id = auth.uid()
                        AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
                        AND lower(btrim(bm.role)) IN ('owner', 'admin', 'stockkeeper', 'manager')
                  )
              )
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.purchase_documents pd
            WHERE pd.id = purchase_items.purchase_document_id
              AND (
                  EXISTS (SELECT 1 FROM public.businesses b WHERE b.id = pd.business_id AND b.owner_id = auth.uid())
                  OR EXISTS (
                      SELECT 1 FROM public.business_members bm
                      WHERE bm.business_id = pd.business_id
                        AND bm.user_id = auth.uid()
                        AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
                        AND lower(btrim(bm.role)) IN ('owner', 'admin', 'stockkeeper', 'manager')
                  )
              )
        )
    );

DROP POLICY IF EXISTS "Authenticated users expenses policy" ON public.expenses;
DROP POLICY IF EXISTS "Administrator only for expenses" ON public.expenses;
CREATE POLICY "Administrator only for expenses" ON public.expenses
    FOR ALL TO authenticated
    USING (
        EXISTS (
            SELECT 1 FROM public.businesses b
            WHERE b.id = expenses.business_id AND b.owner_id = auth.uid()
        ) OR EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = expenses.business_id
              AND bm.user_id = auth.uid()
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
              AND lower(btrim(bm.role)) IN ('owner', 'admin')
        )
    )
    WITH CHECK (
        EXISTS (
            SELECT 1 FROM public.businesses b
            WHERE b.id = expenses.business_id AND b.owner_id = auth.uid()
        ) OR EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = expenses.business_id
              AND bm.user_id = auth.uid()
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
              AND lower(btrim(bm.role)) IN ('owner', 'admin')
        )
    );

-- 6. STORAGE POLICIES FOR PRIVATE 'purchase-bills' BUCKET (Strict Business-Scoped Isolation & Backward Compatibility)
DROP POLICY IF EXISTS "Authenticated users can upload purchase bills" ON storage.objects;
CREATE POLICY "Authenticated users can upload purchase bills" ON storage.objects
    FOR INSERT TO authenticated
    WITH CHECK (
        bucket_id = 'purchase-bills'
        AND auth.uid() IS NOT NULL
        AND (
            -- Business-scoped path: folder[1] is business_id
            (storage.foldername(name))[1]::uuid IN (
                SELECT id FROM public.businesses WHERE owner_id = auth.uid()
                UNION
                SELECT business_id FROM public.business_members WHERE user_id = auth.uid() AND (status IS NULL OR lower(btrim(status)) = 'active')
            )
            -- Legacy fallback: folder[1] is user.id, verified against active business membership
            OR (
                (storage.foldername(name))[1] = auth.uid()::text
                AND EXISTS (
                    SELECT 1 FROM public.business_members bm
                    WHERE bm.user_id = auth.uid()
                      AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
                )
            )
        )
    );

DROP POLICY IF EXISTS "Administrator only can read purchase bills" ON storage.objects;
CREATE POLICY "Administrator only can read purchase bills" ON storage.objects
    FOR SELECT TO authenticated
    USING (
        bucket_id = 'purchase-bills'
        AND (
            EXISTS (
                SELECT 1 FROM public.businesses b
                WHERE b.id::text = (storage.foldername(name))[1] AND (b.owner_id = auth.uid() OR EXISTS (SELECT 1 FROM public.business_members bm WHERE bm.business_id = b.id AND bm.user_id = auth.uid() AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active') AND lower(btrim(bm.role)) IN ('owner', 'admin')))
            )
            OR (
                (storage.foldername(name))[1] = auth.uid()::text
                AND EXISTS (
                    SELECT 1 FROM public.business_members bm
                    WHERE bm.user_id = auth.uid()
                      AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
                      AND lower(btrim(bm.role)) IN ('owner', 'admin')
                )
            )
        )
    );

DROP POLICY IF EXISTS "Administrator only can update purchase bills" ON storage.objects;
CREATE POLICY "Administrator only can update purchase bills" ON storage.objects
    FOR UPDATE TO authenticated
    USING (
        bucket_id = 'purchase-bills'
        AND (
            EXISTS (
                SELECT 1 FROM public.businesses b
                WHERE b.id::text = (storage.foldername(name))[1] AND (b.owner_id = auth.uid() OR EXISTS (SELECT 1 FROM public.business_members bm WHERE bm.business_id = b.id AND bm.user_id = auth.uid() AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active') AND lower(btrim(bm.role)) IN ('owner', 'admin')))
            )
            OR (
                (storage.foldername(name))[1] = auth.uid()::text
                AND EXISTS (
                    SELECT 1 FROM public.business_members bm
                    WHERE bm.user_id = auth.uid()
                      AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
                      AND lower(btrim(bm.role)) IN ('owner', 'admin')
                )
            )
        )
    )
    WITH CHECK (
        bucket_id = 'purchase-bills'
        AND (
            EXISTS (
                SELECT 1 FROM public.businesses b
                WHERE b.id::text = (storage.foldername(name))[1] AND (b.owner_id = auth.uid() OR EXISTS (SELECT 1 FROM public.business_members bm WHERE bm.business_id = b.id AND bm.user_id = auth.uid() AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active') AND lower(btrim(bm.role)) IN ('owner', 'admin')))
            )
            OR (
                (storage.foldername(name))[1] = auth.uid()::text
                AND EXISTS (
                    SELECT 1 FROM public.business_members bm
                    WHERE bm.user_id = auth.uid()
                      AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
                      AND lower(btrim(bm.role)) IN ('owner', 'admin')
                )
            )
        )
    );

DROP POLICY IF EXISTS "Administrator only can delete purchase bills" ON storage.objects;
CREATE POLICY "Administrator only can delete purchase bills" ON storage.objects
    FOR DELETE TO authenticated
    USING (
        bucket_id = 'purchase-bills'
        AND (
            EXISTS (
                SELECT 1 FROM public.businesses b
                WHERE b.id::text = (storage.foldername(name))[1] AND (b.owner_id = auth.uid() OR EXISTS (SELECT 1 FROM public.business_members bm WHERE bm.business_id = b.id AND bm.user_id = auth.uid() AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active') AND lower(btrim(bm.role)) IN ('owner', 'admin')))
            )
            OR (
                (storage.foldername(name))[1] = auth.uid()::text
                AND EXISTS (
                    SELECT 1 FROM public.business_members bm
                    WHERE bm.user_id = auth.uid()
                      AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
                      AND lower(btrim(bm.role)) IN ('owner', 'admin')
                )
            )
        )
    );

-- Full privileges reserved for service_role
GRANT ALL ON public.products TO service_role;
GRANT ALL ON public.stock_movements TO service_role;
GRANT ALL ON public.purchase_bills TO service_role;
GRANT ALL ON public.purchase_payments TO service_role;
GRANT ALL ON public.purchase_documents TO service_role;
GRANT ALL ON public.purchase_items TO service_role;
GRANT ALL ON public.expenses TO service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
