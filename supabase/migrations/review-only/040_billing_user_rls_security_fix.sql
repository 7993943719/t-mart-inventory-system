-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION 040: BILLING USER RLS SECURITY FIX (VERSION 2)
-- ============================================================================
-- IMPORTANT: Review only. Do NOT execute on production bagufluurqjjelrvhjqu.
-- Replaces existing SELECT policies on public.sales (sales_member_select) and
-- public.sale_items (sale_items_member_select) with strict role-based and creator-level
-- SELECT isolation policies ensuring Billing users can only read their own invoices.
-- Uses exact lower(btrim(bm.role)) comparison for all role checks.
-- ============================================================================

BEGIN;

-- 1. DROP OBSOLETE SELECT POLICIES
DROP POLICY IF EXISTS "sales_member_select" ON public.sales;
DROP POLICY IF EXISTS "sales_strict_role_select" ON public.sales;
DROP POLICY IF EXISTS "Sales select policy" ON public.sales;

DROP POLICY IF EXISTS "sale_items_member_select" ON public.sale_items;
DROP POLICY IF EXISTS "sale_items_strict_role_select" ON public.sale_items;


-- 2. CREATE STRICT SELECT POLICY FOR PUBLIC.SALES
CREATE POLICY "sales_member_select" ON public.sales
    FOR SELECT TO authenticated
    USING (
        business_id IN (
            SELECT b.id FROM public.businesses b WHERE b.owner_id = auth.uid()
            UNION
            SELECT bm.business_id FROM public.business_members bm
            WHERE bm.user_id = auth.uid()
              AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
              AND (
                  lower(btrim(bm.role)) IN ('owner', 'admin', 'second_admin')
                  OR (lower(btrim(bm.role)) = 'billing' AND sales.user_id = auth.uid())
              )
        )
    );


-- 3. CREATE STRICT SELECT POLICY FOR PUBLIC.SALE_ITEMS
CREATE POLICY "sale_items_member_select" ON public.sale_items
    FOR SELECT TO authenticated
    USING (
        sale_id IN (
            SELECT s.id FROM public.sales s
            WHERE s.business_id IN (
                SELECT b.id FROM public.businesses b WHERE b.owner_id = auth.uid()
                UNION
                SELECT bm.business_id FROM public.business_members bm
                WHERE bm.user_id = auth.uid()
                  AND (bm.status IS NULL OR lower(btrim(bm.status)) = 'active')
                  AND (
                      lower(btrim(bm.role)) IN ('owner', 'admin', 'second_admin')
                      OR (lower(btrim(bm.role)) = 'billing' AND s.user_id = auth.uid())
                  )
            )
        )
    );

NOTIFY pgrst, 'reload schema';

COMMIT;
