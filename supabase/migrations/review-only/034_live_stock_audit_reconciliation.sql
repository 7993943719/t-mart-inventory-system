-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION 034: STOCK AUDIT LIVE INVENTORY RECONCILIATION
-- ============================================================================
-- IMPORTANT: Review only. Do NOT execute on production without approval.
-- Reconciles stock audit expected vs physical counts across all audit cycles
-- between From Date and To Date using post-count movements verified via created_at
-- timestamps, idempotent realtime publication checks, and active membership authorization.
--
-- DESIGN NOTE ON HISTORICAL PRODUCT CATALOGUE:
-- This migration explicitly uses the CURRENT product catalogue and CURRENT stock quantities
-- (products.stock_quantity) for historical audit cycles. It does NOT perform historical
-- product catalogue reconstruction (which would require a separate dedicated snapshot table design).
-- This preserves the existing stock audit reporting workflow safely and efficiently.
--
-- STAFF FILTER SEMANTICS:
-- When filtering by p_staff_id:
-- - Checked = entries submitted by the selected staff member.
-- - Unchecked = products not counted by the selected staff member across cycles.
-- - Completion percentage = selected staff's checked entries divided by total products across selected cycles.
-- ============================================================================

BEGIN;

-- Ensure realtime publication includes audit-relevant tables if publication exists
DO $$
DECLARE
    v_pubname NAME := 'supabase_realtime';
    v_alltables BOOLEAN;
BEGIN
    IF EXISTS (SELECT 1 FROM pg_publication WHERE pubname = v_pubname) THEN
        SELECT puballtables INTO v_alltables FROM pg_publication WHERE pubname = v_pubname;
        IF NOT v_alltables THEN
            IF NOT EXISTS (
                SELECT 1 FROM pg_publication_tables
                WHERE pubname = v_pubname AND schemaname = 'public' AND tablename = 'stock_movements'
            ) THEN
                ALTER PUBLICATION supabase_realtime ADD TABLE public.stock_movements;
            END IF;

            IF NOT EXISTS (
                SELECT 1 FROM pg_publication_tables
                WHERE pubname = v_pubname AND schemaname = 'public' AND tablename = 'sales'
            ) THEN
                ALTER PUBLICATION supabase_realtime ADD TABLE public.sales;
            END IF;

            IF NOT EXISTS (
                SELECT 1 FROM pg_publication_tables
                WHERE pubname = v_pubname AND schemaname = 'public' AND tablename = 'stock_audit_entries'
            ) THEN
                ALTER PUBLICATION supabase_realtime ADD TABLE public.stock_audit_entries;
            END IF;
        END IF;
    END IF;
END $$;

-- Update get_admin_stock_audit_report to include every audit cycle between From Date and To Date
DROP FUNCTION IF EXISTS public.get_admin_stock_audit_report(UUID, UUID, DATE, UUID);
DROP FUNCTION IF EXISTS public.get_admin_stock_audit_report(UUID, UUID, DATE, UUID, DATE, DATE);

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
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    -- Restrict strictly to active Owners and Admins with active status verification
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_caller_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_caller_uid
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
          AND lower(bm.role) IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION 'Access denied: Active Admin or Owner membership required to view audit discrepancy reports.';
    END IF;

    v_from_date := COALESCE(p_from_date, v_ist_month_start);
    v_to_date := COALESCE(p_to_date, v_ist_today);

    IF v_from_date < v_ist_month_start OR v_from_date > v_ist_today THEN
        RAISE EXCEPTION 'From Date (%) must be within the current calendar month (between % and %).', v_from_date, v_ist_month_start, v_ist_today;
    END IF;

    IF v_to_date < v_ist_month_start OR v_to_date > v_ist_today THEN
        RAISE EXCEPTION 'To Date (%) must be within the current calendar month (between % and %).', v_to_date, v_ist_month_start, v_ist_today;
    END IF;

    IF v_from_date > v_to_date THEN
        RAISE EXCEPTION 'From Date cannot be after To Date.';
    END IF;

    -- Get list of available cycles restricted strictly between v_from_date and v_to_date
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


-- Correct Staff Stock Audit Item (Admin Correction with active membership check & preserving original submitted_at timestamp)
CREATE OR REPLACE FUNCTION public.correct_stock_audit_item(
    p_business_id UUID,
    p_audit_entry_id UUID,
    p_corrected_quantity NUMERIC,
    p_reason TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_caller_uid UUID;
    v_entry RECORD;
    v_user_name TEXT;
    v_reason TEXT;
BEGIN
    v_caller_uid := auth.uid();
    IF v_caller_uid IS NULL THEN
        RAISE EXCEPTION 'Authentication required.';
    END IF;

    -- Restrict strictly to active Owners and Admins with active status verification
    IF NOT EXISTS (
        SELECT 1 FROM public.businesses b WHERE b.id = p_business_id AND b.owner_id = v_caller_uid
    ) AND NOT EXISTS (
        SELECT 1 FROM public.business_members bm
        WHERE bm.business_id = p_business_id
          AND bm.user_id = v_caller_uid
          AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
          AND lower(bm.role) IN ('owner', 'admin')
    ) THEN
        RAISE EXCEPTION 'Access denied: Active Admin or Owner membership required to correct audit entries.';
    END IF;

    v_reason := NULLIF(TRIM(p_reason), '');
    IF v_reason IS NULL THEN
        RAISE EXCEPTION 'Correction reason is required.';
    END IF;

    IF COALESCE(p_corrected_quantity, -1) < 0 OR (p_corrected_quantity)::TEXT IN ('NaN', 'Infinity', '-Infinity') THEN
        RAISE EXCEPTION 'Corrected quantity must be a non-negative finite number.';
    END IF;

    -- Lock audit entry row
    SELECT * INTO v_entry
    FROM public.stock_audit_entries
    WHERE id = p_audit_entry_id AND business_id = p_business_id
    FOR UPDATE;

    IF v_entry.id IS NULL THEN
        RAISE EXCEPTION 'Audit entry not found or does not belong to this business.';
    END IF;

    BEGIN
        SELECT full_name INTO v_user_name
        FROM public.profiles
        WHERE id = v_caller_uid;
    EXCEPTION WHEN OTHERS THEN
        v_user_name := NULL;
    END;

    -- Log immutable correction history with separate corrected_at timestamp
    INSERT INTO public.stock_audit_corrections (
        business_id, audit_entry_id, previous_quantity, corrected_quantity, reason, corrected_by, corrected_by_name, corrected_at
    ) VALUES (
        p_business_id, p_audit_entry_id, v_entry.physical_quantity, ROUND(p_corrected_quantity, 3), v_reason, v_caller_uid, COALESCE(v_user_name, 'Admin'), NOW()
    );

    -- Update audit entry physical quantity while PRESERVING original submitted_at and original staff attribution
    UPDATE public.stock_audit_entries
    SET physical_quantity = ROUND(p_corrected_quantity, 3)
    WHERE id = p_audit_entry_id;

    RETURN jsonb_build_object(
        'success', true,
        'audit_entry_id', p_audit_entry_id,
        'new_quantity', ROUND(p_corrected_quantity, 3)
    );
END;
$$;

REVOKE ALL ON FUNCTION public.correct_stock_audit_item(UUID, UUID, NUMERIC, TEXT) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.correct_stock_audit_item(UUID, UUID, NUMERIC, TEXT) TO authenticated, service_role;

NOTIFY pgrst, 'reload schema';

COMMIT;
```

Now let's test building and type-checking with `cmd /c "npx tsc --noEmit && npm run build && git diff --check"` using `run_shell_command`.ros::Run Next.js production build read-only