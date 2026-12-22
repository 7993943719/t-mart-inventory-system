-- ============================================================================
-- REVIEW-ONLY MIGRATION 103: DETERMINISTIC LOCKING STOCK TRIGGER (ROUND 273)
-- ============================================================================
BEGIN;

CREATE OR REPLACE FUNCTION public.apply_stock_movement_authoritative_r273()
RETURNS TRIGGER
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = ''
AS $$
DECLARE
    v_first_id UUID;
    v_second_id UUID;
BEGIN
    IF (TG_OP = 'INSERT') THEN
        UPDATE public.products
        SET stock_quantity = COALESCE(stock_quantity, 0) + NEW.quantity_change,
            updated_at = NOW()
        WHERE id = NEW.product_id AND business_id = NEW.business_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Stock movement error (Insert): Product % not found or business mismatch.', NEW.product_id;
        END IF;

        RETURN NEW;

    ELSIF (TG_OP = 'UPDATE') THEN
        IF OLD.product_id IS DISTINCT FROM NEW.product_id OR OLD.business_id IS DISTINCT FROM NEW.business_id THEN
            -- Deterministic Lock Ordering: Lock OLD and NEW products in ascending UUID order to prevent deadlocks
            IF OLD.product_id < NEW.product_id THEN
                PERFORM 1 FROM public.products WHERE id = OLD.product_id AND business_id = OLD.business_id FOR UPDATE;
                PERFORM 1 FROM public.products WHERE id = NEW.product_id AND business_id = NEW.business_id FOR UPDATE;
            ELSIF OLD.product_id > NEW.product_id THEN
                PERFORM 1 FROM public.products WHERE id = NEW.product_id AND business_id = NEW.business_id FOR UPDATE;
                PERFORM 1 FROM public.products WHERE id = OLD.product_id AND business_id = OLD.business_id FOR UPDATE;
            ELSE
                -- Same product ID, different business ID
                PERFORM 1 FROM public.products WHERE id = OLD.product_id AND (business_id = OLD.business_id OR business_id = NEW.business_id) FOR UPDATE;
            END IF;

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
            -- Same product and business: apply differential change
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
        UPDATE public.products
        SET stock_quantity = COALESCE(stock_quantity, 0) - OLD.quantity_change,
            updated_at = NOW()
        WHERE id = OLD.product_id AND business_id = OLD.business_id;

        IF NOT FOUND THEN
            RAISE EXCEPTION 'Stock movement error (Delete): Product % not found or business mismatch.', OLD.product_id;
        END IF;

        RETURN OLD;
    END IF;

    RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trigger_apply_stock_movement ON public.stock_movements;
DROP TRIGGER IF EXISTS trigger_stock_movement_update_product ON public.stock_movements;
DROP TRIGGER IF EXISTS stock_movement_update_product_trg ON public.stock_movements;

CREATE TRIGGER trigger_apply_stock_movement_authoritative_r273
    AFTER INSERT OR UPDATE OR DELETE ON public.stock_movements
    FOR EACH ROW
    EXECUTE FUNCTION public.apply_stock_movement_authoritative_r273();

COMMIT;
