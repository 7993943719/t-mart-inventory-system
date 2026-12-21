-- LOCAL REVIEW ONLY
-- Fix: allow historical inactive sale_items while enforcing
-- one active row per product per sale.
-- Do not apply to production without separate approval.

BEGIN;

DROP INDEX IF EXISTS public.sale_items_sale_product_unique_idx;

CREATE UNIQUE INDEX sale_items_sale_product_unique_idx
ON public.sale_items (sale_id, product_id)
WHERE is_active IS DISTINCT FROM false;

COMMIT;
