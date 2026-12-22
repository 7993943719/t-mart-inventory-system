-- ============================================================================
-- REVIEW-ONLY MIGRATION 026: GRANT UPDATE ON public.products TO authenticated
-- ============================================================================
-- Target Production Project: bagufluurqjjelrvhjqu
-- Context: Production has RLS enabled and existing RLS policies for products,
--          but the authenticated role is missing table-level UPDATE privilege.
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT APPROVAL.
-- ============================================================================

BEGIN;

-- Grant missing table-level UPDATE privilege to authenticated role (prerequisite for RLS updates)
GRANT UPDATE ON public.products TO authenticated;

NOTIFY pgrst, 'reload schema';

COMMIT;
