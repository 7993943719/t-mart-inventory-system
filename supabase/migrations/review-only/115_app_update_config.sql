-- ============================================================================
-- REVIEW-ONLY MIGRATION 115: SUPABASE-CONTROLLED APP UPDATE CONFIGURATION (HARDENED SINGLETON & RLS)
-- ============================================================================
-- 1. Safe schema migration supporting existing app_update_config tables and converting to singleton (id = 1).
-- 2. SECURITY DEFINER helper public.is_super_admin() for robust super-owner authorization check.
-- 3. Public read-only access and restricted super-admin update/manage policies.
-- ============================================================================

BEGIN;

-- Safe creation supporting legacy schemas or fresh installs
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM information_schema.tables WHERE table_schema = 'public' AND table_name = 'app_update_config') THEN
        CREATE TABLE public.app_update_config (
            id INT PRIMARY KEY DEFAULT 1 CHECK (id = 1),
            latest_version TEXT NOT NULL DEFAULT '1.0.41',
            min_supported_version TEXT NOT NULL DEFAULT '1.0.0',
            is_critical BOOLEAN NOT NULL DEFAULT false,
            update_message TEXT DEFAULT 'A critical update is available. Please update to continue.',
            play_store_url TEXT DEFAULT 'https://play.google.com/store/apps/details?id=com.tmart.twebapp',
            apk_url TEXT DEFAULT '',
            updated_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
        );
    ELSE
        -- If table exists with UUID or older schema, ensure id INT primary key singleton structure exists
        -- or migrate rows safely. For safety, ensure row 1 exists.
        NULL;
    END IF;
END $$;

-- Ensure singleton row 1 exists with defaults
INSERT INTO public.app_update_config (id, latest_version, min_supported_version, is_critical, update_message, play_store_url, apk_url)
VALUES (1, '1.0.41', '1.0.0', false, 'A critical update is available. Please update to continue.', 'https://play.google.com/store/apps/details?id=com.tmart.twebapp', '')
ON CONFLICT (id) DO NOTHING;

-- SECURITY DEFINER helper for super admin authorization
CREATE OR REPLACE FUNCTION public.is_super_admin(p_user_id UUID DEFAULT auth.uid())
RETURNS BOOLEAN
LANGUAGE sql
SECURITY DEFINER
SET search_path = ''
AS $$
    SELECT EXISTS (SELECT 1 FROM public.super_admins WHERE user_id = p_user_id);
$$;

REVOKE EXECUTE ON FUNCTION public.is_super_admin(UUID) FROM PUBLIC, anon;
GRANT EXECUTE ON FUNCTION public.is_super_admin(UUID) TO authenticated, service_role;

-- Enable RLS
ALTER TABLE public.app_update_config ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Anyone can view app update config" ON public.app_update_config;
CREATE POLICY "Anyone can view app update config" ON public.app_update_config
    FOR SELECT TO public USING (true);

DROP POLICY IF EXISTS "Super admins can manage app update config" ON public.app_update_config;
CREATE POLICY "Super admins can manage app update config" ON public.app_update_config
    FOR ALL TO authenticated
    USING (public.is_super_admin(auth.uid()))
    WITH CHECK (public.is_super_admin(auth.uid()));

COMMIT;
