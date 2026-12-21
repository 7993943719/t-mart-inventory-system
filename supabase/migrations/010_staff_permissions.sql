-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION 010: PER-STAFF MODULE PERMISSIONS ON BUSINESS MEMBERS
-- ============================================================================
-- IMPORTANT: Review only. Do NOT execute on production without approval.
-- ============================================================================

BEGIN;

ALTER TABLE IF EXISTS public.business_members
    ADD COLUMN IF NOT EXISTS permissions JSONB DEFAULT NULL;

-- Backfill only unassigned members with role-specific default permissions
-- without overwriting existing customized permission sets
UPDATE public.business_members
SET permissions = CASE
    WHEN lower(role) IN ('owner', 'admin') THEN '["billing", "customers", "inventory", "reports", "staff", "settings", "delivery"]'::jsonb
    WHEN lower(role) = 'billing' THEN '["billing", "customers"]'::jsonb
    WHEN lower(role) = 'stockkeeper' THEN '["inventory"]'::jsonb
    WHEN lower(role) = 'delivery' THEN '["delivery"]'::jsonb
    WHEN lower(role) = 'manager' THEN '["billing", "customers", "inventory", "reports"]'::jsonb
    ELSE '["billing", "inventory"]'::jsonb
END
WHERE permissions IS NULL;

NOTIFY pgrst, 'reload schema';

COMMIT;
