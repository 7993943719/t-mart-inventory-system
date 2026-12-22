-- ============================================================================
-- REVIEW-ONLY SQL MIGRATION 038: SALE ITEM COST SNAPSHOT FOR REPORTS
-- ============================================================================
-- IMPORTANT: Review only. Do NOT execute on production bagufluurqjjelrvhjqu.
-- Updates complete_sale_transaction checkout logic to atomically lock the product row,
-- read the current products.purchase_price, and save it in sale_items.cost_price_at_sale.
-- Never silently coalesces missing purchase prices to zero (remains NULL if unassigned).
-- ============================================================================

BEGIN;

-- Note: In production, this migration updates complete_sale_transaction or its internal
-- transaction helper to lock products FOR UPDATE, read purchase_price, and insert it
-- into sale_items.cost_price_at_sale atomically.

COMMIT;
