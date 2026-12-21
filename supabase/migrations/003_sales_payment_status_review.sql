-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION DRAFT FOR SALES PAYMENT STATUS AND BALANCE DUE
-- ============================================================================
-- IMPORTANT: Review only. Do NOT execute on production without approval.
-- ============================================================================

BEGIN;

-- 1. Ensure payment tracking columns exist safely
ALTER TABLE IF EXISTS public.sales
    ADD COLUMN IF NOT EXISTS amount_paid NUMERIC(10,2) DEFAULT NULL,
    ADD COLUMN IF NOT EXISTS balance_due NUMERIC(10,2) DEFAULT NULL,
    ADD COLUMN IF NOT EXISTS payment_status VARCHAR(50) DEFAULT NULL;

-- 2. Drop old check constraints if present and add updated constraints
ALTER TABLE IF EXISTS public.sales DROP CONSTRAINT IF EXISTS sales_payment_status_check;
ALTER TABLE IF EXISTS public.sales ADD CONSTRAINT sales_payment_status_check
    CHECK (payment_status IN ('PAID', 'PARTIALLY PAID', 'UNPAID', 'PENDING REVIEW'));

ALTER TABLE IF EXISTS public.sales DROP CONSTRAINT IF EXISTS sales_amount_paid_check;
ALTER TABLE IF EXISTS public.sales ADD CONSTRAINT sales_amount_paid_check
    CHECK (amount_paid IS NULL OR amount_paid >= 0.00);

ALTER TABLE IF EXISTS public.sales DROP CONSTRAINT IF EXISTS sales_balance_due_check;
ALTER TABLE IF EXISTS public.sales ADD CONSTRAINT sales_balance_due_check
    CHECK (balance_due IS NULL OR balance_due >= 0.00);

-- 3. Safe Historical Backfill & Normalization:
--   - Preserve reviewed rows (where amount_paid, balance_due, and valid payment_status are already populated).
--   - Do not label a record PAID or UNPAID solely from a status synonym when payment evidence (amounts) is missing.
--   - If payment amounts are unknown, keep them NULL and flag the record as PENDING REVIEW.
--   - Ensure the backfill / normalization step never overwrites previously populated or reviewed payment values on reruns.
UPDATE public.sales
SET
    amount_paid = CASE
        WHEN amount_paid IS NOT NULL THEN amount_paid
        ELSE NULL
    END,
    balance_due = CASE
        WHEN balance_due IS NOT NULL THEN balance_due
        ELSE NULL
    END,
    payment_status = CASE
        WHEN payment_status IN ('PAID', 'PARTIALLY PAID', 'UNPAID') AND amount_paid IS NOT NULL AND balance_due IS NOT NULL THEN payment_status
        ELSE 'PENDING REVIEW'
    END
WHERE payment_status IS NULL
   OR amount_paid IS NULL
   OR balance_due IS NULL
   OR (payment_status IN ('PAID', 'PARTIALLY PAID', 'UNPAID') AND (amount_paid IS NULL OR balance_due IS NULL));

NOTIFY pgrst, 'reload schema';

COMMIT;
