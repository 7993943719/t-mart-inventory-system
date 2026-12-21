-- ============================================================================
-- REVIEW-ONLY MIGRATION 102: AUTHORITATIVE STOCK MOVEMENT TRIGGER CORRECTION (ROUND 271)
-- ============================================================================
-- Ensures INSERT, UPDATE, and DELETE on public.stock_movements maintain
-- products.stock_quantity exactly once, supporting old/new ID/business changes,
-- and preventing duplicate trigger executions.
-- ============================================================================

BEGIN;

-- 1. Unified Authoritative Trigger Function handling INSERT, UPDATE, and DELETE
CREATE OR REPLACE FUNCTION public.apply_stock_movement_authoritative()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
BEGIN
    IF (TG_OP = 'INSERT') THEN
        UPDATE public.products
        SET stock_quantity = COALESCE(stock_quantity, 0) + NEW.quantity_change,
            updated_at = NOW()
        WHERE id = NEW.product_id AND business_id = NEW.business_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Stock movement error: Product % not found or does not belong to business %.', NEW.product_id, NEW.business_id;
        END IF;

        RETURN NEW;

    ELSIF (TG_OP = 'UPDATE') THEN
        -- If product or business changed, reverse old on old product and apply new on new product
        IF OLD.product_id IS DISTINCT FROM NEW.product_id OR OLD.business_id IS DISTINCT FROM NEW.business_id THEN
            -- Reverse old
            UPDATE public.products
            SET stock_quantity = COALESCE(stock_quantity, 0) - OLD.quantity_change,
                updated_at = NOW()
            WHERE id = OLD.product_id AND business_id = OLD.business_id;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'Stock movement error (Update - Old Product): Product % not found or business mismatch.', OLD.product_id;
            END IF;

            -- Apply new
            UPDATE public.products
            SET stock_quantity = COALESCE(stock_quantity, 0) + NEW.quantity_change,
                updated_at = NOW()
            WHERE id = NEW.product_id AND business_id = NEW.business_id;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'Stock movement error (Update - New Product): Product % not found or business mismatch.', NEW.product_id;
            END IF;
        ELSE
            -- Same product/business: apply differential change (new - old)
            UPDATE public.products
            SET stock_quantity = COALESCE(stock_quantity, 0) - OLD.quantity_change + NEW.quantity_change,
                updated_at = NOW()
            WHERE id = NEW.product_id AND business_id = NEW.business_id;

            IF NOT FOUND THEN
                RAISE EXCEPTION 'Stock movement error (Update): Product % not found or business mismatch.', NEW.product_id;
            END IF;
        END IF;

        RETURN NEW;

    ELSIF (TG_OP = 'DELETE') THEN
        -- Reverse OLD quantity without accessing NEW
        UPDATE public.products
        SET stock_quantity = COALESCE(stock_quantity, 0) - OLD.quantity_change,
            updated_at = NOW()
        WHERE id = OLD.product_id AND business_id = OLD.business_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Stock movement error (Delete): Product % not found or business mismatch.', OLD.product_id;
        END IF;

        RETURN OLD;
    End IF;

    RETURN NULL;
END;
$$;

-- 2. Drop obsolete or duplicate triggers to prevent double execution
DROP TRIGGER IF EXISTS trigger_apply_stock_movement ON public.stock_movements;
DROP TRIGGER IF EXISTS trigger_stock_movement_update_product ON public.stock_movements;
DROP TRIGGER IF EXISTS stock_movement_update_product_trg ON public.stock_movements;

-- 3. Attach authoritative AFTER trigger ensuring single execution per row
CREATE TRIGGER trigger_apply_stock_movement_authoritative
    AFTER INSERT OR UPDATE OR DELETE ON public.stock_movements
    FOR EACH ROW
    EXECUTE FUNCTION public.apply_stock_movement_authoritative();

COMMIT;
