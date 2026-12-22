-- ============================================================================
-- FORWARD-ONLY REVIEW MIGRATION 051: SUPPLIER RETURNS COMPLETE ENHANCEMENT
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT EXPLICIT APPROVAL.
-- ============================================================================

BEGIN;

-- 1. Sequential Return Reference Number Sequence & Column
CREATE SEQUENCE IF NOT EXISTS public.supplier_return_ref_seq START WITH 1 INCREMENT BY 1;

ALTER TABLE IF EXISTS public.supplier_returns
ADD COLUMN IF NOT EXISTS reference_no TEXT NULL;

-- Backfill existing returns without reference numbers
DO $$
DECLARE
    r RECORD;
    v_seq INT;
BEGIN
    FOR r IN SELECT id FROM public.supplier_returns WHERE reference_no IS NULL ORDER BY created_at ASC
    LOOP
        v_seq := nextval('public.supplier_return_ref_seq');
        UPDATE public.supplier_returns
        SET reference_no = 'RET-' || lpad(v_seq::text, 4, '0')
        WHERE id = r.id;
    END IF;
END $$;

-- Trigger to automatically assign RET-XXXX on insert if null
CREATE OR REPLACE FUNCTION public.assign_supplier_return_reference_no()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
BEGIN
    IF NEW.reference_no IS NULL OR btrim(NEW.reference_no) = '' THEN
        NEW.reference_no := 'RET-' || lpad(nextval('public.supplier_return_ref_seq')::text, 4, '0');
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_assign_supplier_return_reference_no ON public.supplier_returns;
CREATE TRIGGER trg_assign_supplier_return_reference_no
BEFORE INSERT ON public.supplier_returns
FOR EACH ROW EXECUTE FUNCTION public.assign_supplier_return_reference_no();

COMMIT;
