-- ============================================================================
-- LOCAL SUPABASE DEVELOPMENT TEST USER LINKING (PORT 54322)
-- ============================================================================
-- Links GoTrue Auth users ('swipe@gmail.com' and 'localowner@tweb.local')
-- to profiles, businesses, business_members, subscriptions, and balnora_staff_access.
-- ============================================================================

CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE TABLE IF NOT EXISTS public.profiles (
    id UUID PRIMARY KEY REFERENCES auth.users(id) ON DELETE CASCADE,
    full_name TEXT,
    role TEXT DEFAULT 'OWNER',
    phone TEXT,
    created_at TIMESTAMP WITH TIME ZONE DEFAULT NOW()
);

ALTER TABLE public.business_members ADD COLUMN IF NOT EXISTS status TEXT DEFAULT 'active';
ALTER TABLE public.subscriptions ADD COLUMN IF NOT EXISTS status TEXT DEFAULT 'active';
ALTER TABLE public.subscriptions ADD COLUMN IF NOT EXISTS enabled_features JSONB DEFAULT '["pos", "billing", "inventory", "balnora"]'::jsonb;

DO $$
DECLARE
    u record;
    v_biz_id UUID := 'b1111111-1111-1111-1111-111111111111';
BEGIN
    FOR u IN SELECT id, email FROM auth.users LOOP
        -- 1. Create profile
        INSERT INTO public.profiles (id, full_name, role)
        VALUES (u.id, 'Rahul Sharma', 'OWNER')
        ON CONFLICT (id) DO NOTHING;

        -- 2. Create business
        INSERT INTO public.businesses (id, name, business_type, phone, owner_id)
        VALUES (v_biz_id, 'TWEB Supermarket Demo', 'Supermarket', '9876543210', u.id)
        ON CONFLICT (id) DO NOTHING;

        -- 3. Create business membership
        INSERT INTO public.business_members (business_id, user_id, role, status)
        VALUES (v_biz_id, u.id, 'OWNER', 'active')
        ON CONFLICT (business_id, user_id) DO NOTHING;

        -- 4. Create subscription
        INSERT INTO public.subscriptions (business_id, status, enabled_features)
        VALUES (v_biz_id, 'active', '["pos", "billing", "inventory", "balnora"]'::jsonb)
        ON CONFLICT DO NOTHING;

        -- 5. Grant Balnora access
        INSERT INTO public.balnora_staff_access (business_id, user_id, granted_by)
        VALUES (v_biz_id, u.id, u.id)
        ON CONFLICT (business_id, user_id) DO NOTHING;
    END LOOP;
END $$;
