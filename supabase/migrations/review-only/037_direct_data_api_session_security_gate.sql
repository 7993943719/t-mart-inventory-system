-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION 037 (VERSION 8): FULL PRODUCTION RPC SESSION-GATE
-- ============================================================================
-- IMPORTANT: Review only. Do NOT execute on production bagufluurqjjelrvhjqu.
-- Establishes database-level active session and mandatory password-change enforcement
-- across all business data tables, storage objects, platform tables (super_admins),
-- and externally callable SECURITY DEFINER RPCs with exact reconciled signatures.
-- ============================================================================

BEGIN;

-- 1. SECURE ACTIVE SESSION & MANDATORY PASSWORD-CHANGE VALIDATION FUNCTION
CREATE OR REPLACE FUNCTION public.is_active_session()
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_session_id_text TEXT;
    v_session_id UUID;
    v_is_valid BOOLEAN := false;
BEGIN
    -- Allow legitimate trusted service_role execution paths
    IF (auth.jwt() ->> 'role') = 'service_role' OR auth.role() = 'service_role' THEN
        RETURN true;
    END IF;

    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RETURN false;
    END IF;

    -- Extract session_id claim safely from auth.jwt()
    BEGIN
        v_session_id_text := auth.jwt() ->> 'session_id';
        IF v_session_id_text IS NULL OR v_session_id_text = '' THEN
            RETURN false;
        END IF;
        v_session_id := v_session_id_text::UUID;
    EXCEPTION WHEN OTHERS THEN
        RETURN false;
    END;

    -- Verify active session in auth.sessions AND check server-side must_change_password in auth.users
    SELECT INTO v_is_valid EXISTS (
        SELECT 1
        FROM auth.sessions s
        JOIN auth.users u ON u.id = s.user_id
        WHERE s.id = v_session_id
          AND s.user_id = v_caller_uid
          AND (s.not_after IS NULL OR s.not_after > statement_timestamp())
          AND ((u.raw_app_meta_data ->> 'must_change_password') IS DISTINCT FROM 'true')
    );

    RETURN COALESCE(v_is_valid, false);
END;
$$;

REVOKE ALL ON FUNCTION public.is_active_session() FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_active_session() TO authenticated, service_role;


-- 2. STATEMENT-LEVEL RESTRICTIVE RLS POLICIES ACROSS ALL PUBLIC BUSINESS & PLATFORM TABLES
DO $$
DECLARE
    t TEXT;
    tbls TEXT[] := ARRAY[
        'businesses', 'sales', 'sale_items', 'products', 'purchase_bills', 'purchase_items',
        'stock_movements', 'business_members', 'expenses', 'customers', 'categories',
        'product_batches', 'supplier_returns', 'stock_disposals', 'supplier_return_handovers',
        'supplier_return_payments', 'stock_audit_cycles', 'stock_audit_entries', 'stock_audit_corrections',
        'stock_audit_snapshots', 'purchase_documents', 'purchase_payments', 'purchase_bill_deletions',
        'staff_attendance', 'staff_salary_settings', 'vendors', 'profiles', 'product_batch_disposals',
        'product_batch_movements', 'stock_checks', 'stock_check_items', 'stock_check_photos',
        'stock_check_item_observations', 'business_invitations', 'subscriptions',
        'subscription_payment_submissions', 'subscription_activation_logs'
    ];
BEGIN
    FOREACH t IN ARRAY tbls LOOP
        IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = t) THEN
            EXECUTE format('ALTER TABLE public.%I ENABLE ROW LEVEL SECURITY;', t);
            EXECUTE format('DROP POLICY IF EXISTS %I ON public.%I;', 'Session gate ' || t || ' restrictive', t);
            EXECUTE format(
                'CREATE POLICY %I ON public.%I AS RESTRICTIVE FOR ALL TO authenticated USING ((SELECT public.is_active_session())) WITH CHECK ((SELECT public.is_active_session()));',
                'Session gate ' || t || ' restrictive', t
            );
        END IF;
    END LOOP;
END $$;


-- 3. SUPER_ADMINS RESTRICTIVE RLS POLICY (Preserving is_super_admin() authorization)
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'super_admins') THEN
        ALTER TABLE public.super_admins ENABLE ROW LEVEL SECURITY;
        DROP POLICY IF EXISTS "Session gate super_admins restrictive" ON public.super_admins;
        CREATE POLICY "Session gate super_admins restrictive" ON public.super_admins
            AS RESTRICTIVE FOR ALL TO authenticated
            USING ((SELECT public.is_active_session() AND public.is_super_admin(auth.uid())))
            WITH CHECK ((SELECT public.is_active_session() AND public.is_super_admin(auth.uid())));
    END IF;
END $$;


-- 4. STORAGE OBJECTS RESTRICTIVE RLS POLICY (Without ALTER TABLE on storage.objects)
DO $$
BEGIN
    IF EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'storage' AND table_name = 'objects') THEN
        DROP POLICY IF EXISTS "Session gate storage_objects restrictive" ON storage.objects;
        CREATE POLICY "Session gate storage_objects restrictive" ON storage.objects
            AS RESTRICTIVE FOR ALL TO authenticated
            USING ((SELECT public.is_active_session()))
            WITH CHECK ((SELECT public.is_active_session()));
    END IF;
END $$;


-- 5. HARDEN SECURITY DEFINER RPCs WITH EXPLICIT SESSION & PASSWORD GATE CHECKS

-- A. Secure Super Admin Helper (Prevents arbitrary user probing)
CREATE OR REPLACE FUNCTION public.is_super_admin(p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
STABLE
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF (auth.jwt() ->> 'role') = 'service_role' OR auth.role() = 'service_role' THEN
        RETURN EXISTS (SELECT 1 FROM public.super_admins WHERE user_id = p_user_id);
    END IF;

    IF p_user_id <> auth.uid() THEN
        RETURN false;
    END IF;

    IF NOT (SELECT public.is_active_session()) THEN
        RETURN false;
    END IF;

    RETURN EXISTS (
        SELECT 1 FROM public.super_admins
        WHERE user_id = p_user_id
    );
END;
$$;

REVOKE ALL ON FUNCTION public.is_super_admin(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_super_admin(UUID) TO authenticated, service_role;


-- B. Secure Bill Profit Report RPC
CREATE OR REPLACE FUNCTION public.get_secure_bill_profit_report(
    p_business_id UUID,
    p_from_date TIMESTAMPTZ DEFAULT NULL,
    p_to_date TIMESTAMPTZ DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_is_authorized BOOLEAN := false;
    v_result JSONB;
BEGIN
    IF NOT (SELECT public.is_active_session()) THEN
        RAISE EXCEPTION 'Access denied: Active session with valid credentials required.';
    END IF;

    v_caller_uid := auth.uid();

    SELECT INTO v_is_authorized (
        EXISTS (SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_caller_uid)
        OR
        EXISTS (
            SELECT 1 FROM public.business_members bm
            WHERE bm.business_id = p_business_id
              AND bm.user_id = v_caller_uid
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
              AND (
                  lower(bm.role) IN ('owner', 'accountant')
                  OR (bm.permissions IS NOT NULL AND (bm.permissions ? 'finance.view' OR bm.permissions ? 'financials' OR bm.permissions ? 'cost_view'))
              )
        )
    );

    IF NOT v_is_authorized THEN
        RAISE EXCEPTION 'Access denied: Insufficient financial permissions ("finance.view") for this business.';
    END IF;

    SELECT jsonb_agg(
        jsonb_build_object(
            'sale_id', s.id,
            'invoice_number', s.invoice_number,
            'bill_date', s.created_at,
            'customer_name', COALESCE(s.customer_name, 'Walk-in Customer'),
            'total_amount', s.total_amount,
            'subtotal', s.subtotal,
            'discount', COALESCE(s.discount, 0),
            'net_sales', (s.subtotal - COALESCE(s.discount, 0)),
            'has_all_costs', item_costs.has_all_costs,
            'cogs', CASE WHEN item_costs.has_all_costs THEN item_costs.total_cogs ELSE NULL END,
            'gross_profit', CASE WHEN item_costs.has_all_costs THEN (s.subtotal - COALESCE(s.discount, 0)) - item_costs.total_cogs ELSE NULL END,
            'profit_margin', CASE WHEN item_costs.has_all_costs AND (s.subtotal - COALESCE(s.discount, 0)) > 0
                THEN ROUND(((((s.subtotal - COALESCE(s.discount, 0)) - item_costs.total_cogs) / (s.subtotal - COALESCE(s.discount, 0))) * 100), 2)
                ELSE NULL
            END,
            'cost_status', CASE WHEN item_costs.has_all_costs THEN 'VERIFIED' ELSE 'PURCHASE PRICE MISSING' END
        ) ORDER BY s.created_at DESC
    ) INTO v_result
    FROM public.sales s
    LEFT JOIN LATERAL (
        SELECT
            SUM(si.quantity * si.cost_price_at_sale) AS total_cogs,
            BOOL_AND(si.cost_price_at_sale IS NOT NULL AND si.cost_price_at_sale >= 0) AS has_all_costs
        FROM public.sale_items si
        WHERE si.sale_id = s.id
    ) item_costs ON true
    WHERE s.business_id = p_business_id
      AND s.payment_status NOT ILIKE '%cancel%'
      AND s.payment_status NOT ILIKE '%void%'
      AND (p_from_date IS NULL OR s.created_at >= p_from_date)
      AND (p_to_date IS NULL OR s.created_at <= p_to_date);

    RETURN COALESCE(v_result, '[]'::JSONB);
END;
$$;

REVOKE ALL ON FUNCTION public.get_secure_bill_profit_report(UUID, TIMESTAMPTZ, TIMESTAMPTZ) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_secure_bill_profit_report(UUID, TIMESTAMPTZ, TIMESTAMPTZ) TO authenticated, service_role;


-- C. Admin Stock Audit Report RPC (6-argument signature)
CREATE OR REPLACE FUNCTION public.get_admin_stock_audit_report(
    p_business_id UUID,
    p_cycle_id UUID DEFAULT NULL,
    p_cycle_date DATE DEFAULT NULL,
    p_staff_id UUID DEFAULT NULL,
    p_from_date DATE DEFAULT NULL,
    p_to_date DATE DEFAULT NULL
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_ist_today DATE := (NOW() AT TIME ZONE 'Asia/Kolkata')::DATE;
    v_ist_month_start DATE := date_trunc('month', (NOW() AT TIME ZONE 'Asia/Kolkata'))::DATE;
    v_from_date DATE;
    v_to_date DATE;
    v_total_products INT := 0;
    v_checked_count INT := 0;
    v_unchecked_count INT := 0;
    v_shortage_count INT := 0;
    v_excess_count INT := 0;
    v_matched_count INT := 0;
    v_items JSONB;
    v_cycles JSONB;
    v_cycle_count INT := 0;
BEGIN
    IF NOT (SELECT public.is_active_session()) THEN
        RAISE EXCEPTION 'Access denied: Active session with valid credentials required.';
    END IF;

    v_caller_uid := auth.uid();

    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_caller_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_caller_uid
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
          AND lower(bm.role) IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION 'Access denied: Active Admin or Owner membership required.';
    END IF;

    v_from_date := COALESCE(p_from_date, v_ist_month_start);
    v_to_date := COALESCE(p_to_date, v_ist_today);

    SELECT jsonb_agg(
        jsonb_build_object('id', id, 'cycle_date', cycle_date, 'status', status) ORDER BY cycle_date DESC
    ) INTO v_cycles
    FROM public.stock_audit_cycles
    WHERE business_id = p_business_id
      AND cycle_date BETWEEN v_from_date AND v_to_date;

    SELECT COUNT(*) INTO v_total_products FROM public.products WHERE business_id = p_business_id;

    SELECT COUNT(*) INTO v_cycle_count
    FROM public.stock_audit_cycles
    WHERE business_id = p_business_id
      AND cycle_date BETWEEN v_from_date AND v_to_date
      AND (p_cycle_id IS NULL OR id = p_cycle_id)
      AND (p_cycle_date IS NULL OR cycle_date = p_cycle_date);

    IF v_cycle_count = 0 THEN
        RETURN jsonb_build_object(
            'success', true,
            'from_date', v_from_date,
            'to_date', v_to_date,
            'total_products', 0,
            'checked_count', 0,
            'unchecked_count', 0,
            'shortage_count', 0,
            'excess_count', 0,
            'matched_count', 0,
            'completion_percentage', 0,
            'items', '[]'::JSONB,
            'cycles', COALESCE(v_cycles, '[]'::JSONB)
        );
    END IF;

    SELECT
        jsonb_agg(
            jsonb_build_object(
                'audit_entry_id', e.id,
                'cycle_id', c.id,
                'cycle_date', c.cycle_date,
                'product_id', p.id,
                'name', p.name,
                'barcode', COALESCE(p.barcode, ''),
                'category', COALESCE(p.category, 'General'),
                'unit', COALESCE(p.unit, 'Piece'),
                'is_checked', CASE WHEN e.id IS NOT NULL THEN true ELSE false END,
                'original_physical_quantity', COALESCE(e.physical_quantity, 0),
                'post_count_movement_quantity', COALESCE(m.post_movement, 0),
                'adjusted_physical_quantity', COALESCE(e.physical_quantity, 0) + COALESCE(m.post_movement, 0),
                'current_expected_quantity', COALESCE(p.stock_quantity, 0),
                'difference', (COALESCE(e.physical_quantity, 0) + COALESCE(m.post_movement, 0)) - COALESCE(p.stock_quantity, 0),
                'discrepancy_type', CASE
                    WHEN e.id IS NULL THEN 'UNCHECKED'
                    WHEN ((COALESCE(e.physical_quantity, 0) + COALESCE(m.post_movement, 0)) - COALESCE(p.stock_quantity, 0)) < 0 THEN 'SHORTAGE'
                    WHEN ((COALESCE(e.physical_quantity, 0) + COALESCE(m.post_movement, 0)) - COALESCE(p.stock_quantity, 0)) > 0 THEN 'EXCESS'
                    ELSE 'MATCHED'
                END,
                'submitted_by', e.submitted_by,
                'submitted_by_name', COALESCE(e.submitted_by_name, 'Staff Member'),
                'submitted_at', e.submitted_at
            ) ORDER BY c.cycle_date DESC, p.name ASC
        ),
        COUNT(e.id),
        COUNT(CASE WHEN e.id IS NOT NULL AND ((COALESCE(e.physical_quantity, 0) + COALESCE(m.post_movement, 0)) - COALESCE(p.stock_quantity, 0)) < 0 THEN 1 END),
        COUNT(CASE WHEN e.id IS NOT NULL AND ((COALESCE(e.physical_quantity, 0) + COALESCE(m.post_movement, 0)) - COALESCE(p.stock_quantity, 0)) > 0 THEN 1 END),
        COUNT(CASE WHEN e.id IS NOT NULL AND ((COALESCE(e.physical_quantity, 0) + COALESCE(m.post_movement, 0)) - COALESCE(p.stock_quantity, 0)) = 0 THEN 1 END)
    INTO v_items, v_checked_count, v_shortage_count, v_excess_count, v_matched_count
    FROM public.stock_audit_cycles c
    JOIN public.products p ON p.business_id = c.business_id
    LEFT JOIN public.stock_audit_entries e
      ON e.product_id = p.id AND e.cycle_id = c.id AND e.business_id = p_business_id
      AND (p_staff_id IS NULL OR e.submitted_by = p_staff_id)
    LEFT JOIN LATERAL (
        SELECT SUM(sm.quantity_change) AS post_movement
        FROM public.stock_movements sm
        WHERE sm.business_id = p_business_id
          AND sm.product_id = p.id
          AND e.submitted_at IS NOT NULL
          AND sm.created_at > e.submitted_at
          AND sm.movement_type IN ('purchase', 'sale', 'return', 'damage', 'adjustment', 'stock_count')
    ) m ON true
    WHERE c.business_id = p_business_id
      AND c.cycle_date BETWEEN v_from_date AND v_to_date
      AND (p_cycle_id IS NULL OR c.id = p_cycle_id)
      AND (p_cycle_date IS NULL OR c.cycle_date = p_cycle_date);

    v_unchecked_count := GREATEST(0, (v_total_products * v_cycle_count) - v_checked_count);

    RETURN jsonb_build_object(
        'success', true,
        'from_date', v_from_date,
        'to_date', v_to_date,
        'total_products', v_total_products * v_cycle_count,
        'checked_count', v_checked_count,
        'unchecked_count', v_unchecked_count,
        'shortage_count', v_shortage_count,
        'excess_count', v_excess_count,
        'matched_count', v_matched_count,
        'completion_percentage', CASE WHEN (v_total_products * v_cycle_count) > 0 THEN ROUND((v_checked_count::NUMERIC / (v_total_products * v_cycle_count)::NUMERIC) * 100, 1) ELSE 0 END,
        'items', COALESCE(v_items, '[]'::JSONB),
        'cycles', COALESCE(v_cycles, '[]'::JSONB)
    );
END;
$$;

REVOKE ALL ON FUNCTION public.get_admin_stock_audit_report(UUID, UUID, DATE, UUID, DATE, DATE) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.get_admin_stock_audit_report(UUID, UUID, DATE, UUID, DATE, DATE) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
