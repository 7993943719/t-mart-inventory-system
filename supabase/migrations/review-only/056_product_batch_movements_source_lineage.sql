-- ============================================================================
-- REVIEW-ONLY SCHEMA MIGRATION 056: PRODUCT BATCH MOVEMENTS SOURCE LINEAGE & IDEMPOTENCY
-- ============================================================================
-- Target Production Project: bagufluurqjjelrvhjqu
-- Test Project: cneqnhgudhkxvkiuzznm (Ignore completely)
-- ============================================================================

BEGIN;

-- 1. ADD SOURCE BATCH MOVEMENT ID LINKAGE WITH ON DELETE RESTRICT
ALTER TABLE public.product_batch_movements
ADD COLUMN IF NOT EXISTS source_batch_movement_id UUID REFERENCES public.product_batch_movements(id) ON DELETE RESTRICT;

CREATE INDEX IF NOT EXISTS idx_product_batch_movements_source_id
ON public.product_batch_movements(source_batch_movement_id)
WHERE source_batch_movement_id IS NOT NULL;

-- 2. ENFORCE DATABASE-LEVEL UNIQUE PARTIAL INDEX FOR SINGLE-RESTORATION IDEMPOTENCY
CREATE UNIQUE INDEX IF NOT EXISTS idx_product_batch_movements_unique_source_restoration
ON public.product_batch_movements (source_batch_movement_id)
WHERE source_batch_movement_id IS NOT NULL
  AND movement_type = 'adjustment'
  AND quantity_change > 0;

-- 3. READ-ONLY DUPLICATE-SOURCE RESTORATION DETECTION QUERY (DIAGNOSTIC)
/*
SELECT source_batch_movement_id, COUNT(*) AS restoration_count
FROM public.product_batch_movements
WHERE source_batch_movement_id IS NOT NULL
  AND movement_type = 'adjustment'
  AND quantity_change > 0
GROUP BY source_batch_movement_id
HAVING COUNT(*) > 1;
*/

NOTIFY pgrst, 'reload schema';

COMMIT;
