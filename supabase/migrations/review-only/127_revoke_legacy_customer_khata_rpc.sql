-- ============================================================
-- TWEB MIGRATION 127
-- REVOKE LEGACY LINK-ROTATION KHATA RPC (HARDENED SIGNATURE CHECK)
-- ============================================================
--
-- DEPENDS ON:
-- Migration 125: public.create_customer_khata_link(UUID, UUID, TEXT)
-- Migration 126: public.get_or_create_customer_khata_link(UUID, UUID)
--
-- PURPOSE:
-- Explicitly revoke execution permissions on the legacy, obsolete
-- create_customer_khata_link(UUID, UUID, TEXT) function using
-- exact regprocedure catalog resolution to prevent accidental or
-- unauthorized token rotation/revocation.
--
-- IMPORTANT:
-- Review and test before applying.
-- This migration does not execute against production by itself.
--
-- ============================================================

BEGIN;

DO $$
BEGIN
    IF to_regprocedure('public.create_customer_khata_link(uuid,uuid,text)') IS NOT NULL THEN
        REVOKE ALL ON FUNCTION public.create_customer_khata_link(UUID, UUID, TEXT)
        FROM PUBLIC, anon, authenticated, service_role;
    END IF;
END $$;

COMMIT;

-- ============================================================
-- END OF MIGRATION 127
-- ============================================================
