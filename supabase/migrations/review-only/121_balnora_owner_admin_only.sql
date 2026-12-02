-- ============================================================================
-- REVIEW-ONLY MIGRATION 121: RESTRICT KATHA LEDGER TO OWNER AND ADMIN ONLY
-- ============================================================================
-- Updates balnora_has_access to strictly require balnora_is_owner_or_admin,
-- denying access to staff, managers, billing, stock keepers, and delivery roles.
-- ============================================================================

BEGIN;

CREATE OR REPLACE FUNCTION public.balnora_has_access(p_business_id UUID, p_user_id UUID)
RETURNS BOOLEAN
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    -- Strictly restrict Katha Ledger access to Owner and Admin / Second Admin only
    RETURN public.balnora_is_owner_or_admin(p_business_id, p_user_id);
END;
$$;

REVOKE EXECUTE ON FUNCTION public.balnora_has_access(UUID, UUID) FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.balnora_has_access(UUID, UUID) TO service_role;

COMMIT;

NOTIFY pgrst, 'reload schema';
