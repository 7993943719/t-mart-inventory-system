-- ============================================================================
-- FORWARD-ONLY REVIEW MIGRATION 052: SUPPLIER RETURNS REFERENCE SEQUENCE FIX
-- Target Production Project: bagufluurqjjelrvhjqu
-- REVIEW ONLY. DO NOT EXECUTE ON PRODUCTION WITHOUT EXPLICIT APPROVAL.
-- ============================================================================

BEGIN;

-- 1. Create robust sequence starting from 1
CREATE SEQUENCE IF NOT EXISTS public.supplier_return_ref_seq START WITH 1 INCREMENT BY 1;

-- Add reference_no column if not exists
ALTER TABLE IF EXISTS public.supplier_returns
ADD COLUMN IF NOT EXISTS reference_no TEXT NULL;

-- 2. Synchronize sequence with existing RET reference numbers and backfill nulls safely
DO $$
DECLARE
    max_num INT;
    r RECORD;
    v_seq INT;
BEGIN
    -- Extract max numeric suffix from existing RET-XXXX format if present
    SELECT MAX(SUBSTRING(reference_no FROM '[0-9]+')::INT) INTO max_num
    FROM public.supplier_returns
    WHERE reference_no LIKE 'RET-%';

    IF max_num IS NOT NULL AND max_num > 0 THEN
        PERFORM setval('public.supplier_return_ref_seq', max_num);
    END IF;

    -- Backfill any rows that still lack a reference_no
    FOR r IN SELECT id FROM public.supplier_returns WHERE reference_no IS NULL ORDER BY created_at ASC
    LOOP
        v_seq := nextval('public.supplier_return_ref_seq');
        UPDATE public.supplier_returns
        SET reference_no = 'RET-' || lpad(v_seq::text, GREATEST(4, length(v_seq::text)), '0')
        WHERE id = r.id;
    END LOOP;
END;
$$;

-- 3. Unique index to prevent duplicate reference numbers globally
CREATE UNIQUE INDEX IF NOT EXISTS idx_supplier_returns_reference_no
ON public.supplier_returns (reference_no)
WHERE reference_no IS NOT NULL;

-- 4. Concurrency-safe trigger function supporting RET-XXXX without truncation above 9999
CREATE OR REPLACE FUNCTION public.assign_supplier_return_reference_no()
RETURNS TRIGGER
LANGUAGE plpgsql
AS $$
DECLARE
    v_seq INT;
BEGIN
    IF NEW.reference_no IS NULL OR btrim(NEW.reference_no) = '' THEN
        v_seq := nextval('public.supplier_return_ref_seq');
        NEW.reference_no := 'RET-' || lpad(v_seq::text, GREATEST(4, length(v_seq::text)), '0');
    END IF;
    RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_assign_supplier_return_reference_no ON public.supplier_returns;
CREATE TRIGGER trg_assign_supplier_return_reference_no
BEFORE INSERT ON public.supplier_returns
FOR EACH ROW EXECUTE FUNCTION public.assign_supplier_return_reference_no();

COMMIT;
