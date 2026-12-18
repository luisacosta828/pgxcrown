-- =============================================================================
-- Example 08: ACID Cache-Aside Pattern, Trigger Invalidation & TTL Sweeper
-- =============================================================================
-- Shows PostgreSQL's unique superpower compared to external Redis:
--   - Reads hit shared-memory cache first with zero network hops
--   - Misses load from relational SQL and warm the shared cache
--   - AFTER UPDATE / DELETE trigger automatically invalidates stale keys
--   - Dynamic background worker sweeps expired entries asynchronously

SELECT redis_flushall();

CREATE TABLE IF NOT EXISTS public.demo_products (
  id         int PRIMARY KEY,
  sku        text NOT NULL,
  price_cent int NOT NULL
);

TRUNCATE public.demo_products;
INSERT INTO public.demo_products VALUES
  (1, 'SKU-NVME-1TB', 8999),
  (2, 'SKU-RAM-32GB', 11499);

-- Cache-aside reader: checks shared memory first, falls back to SQL on miss
CREATE OR REPLACE FUNCTION public.get_product_cached(p_id int)
RETURNS text
LANGUAGE plpgsql
AS $$
DECLARE
  v_key text := 'product:' || p_id;
  v_val text;
BEGIN
  v_val := redis_get(v_key);
  IF v_val IS NOT NULL THEN
    RETURN v_val;
  END IF;

  SELECT sku || ':' || price_cent
  INTO v_val
  FROM public.demo_products
  WHERE id = p_id;

  IF v_val IS NOT NULL THEN
    PERFORM redis_set(v_key, v_val, 30000);
  END IF;
  RETURN v_val;
END;
$$;

-- Trigger that invalidates shared-memory cache whenever the row changes
CREATE OR REPLACE FUNCTION public.trg_invalidate_product_cache()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
  PERFORM redis_del('product:' || COALESCE(NEW.id, OLD.id));
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS trg_demo_products_cache ON public.demo_products;
CREATE TRIGGER trg_demo_products_cache
AFTER UPDATE OR DELETE ON public.demo_products
FOR EACH ROW EXECUTE FUNCTION public.trg_invalidate_product_cache();

-- 1. First read: cache miss -> populates shared cache
SELECT public.get_product_cached(1) AS first_read_miss_warms_cache;
-- 2. Second read: shared-memory hit
SELECT public.get_product_cached(1) AS second_read_hit;

-- 3. Update SQL row -> trigger invalidates cache key immediately
UPDATE public.demo_products SET price_cent = 7999 WHERE id = 1;
SELECT redis_exists('product:1') AS invalidated_by_trigger;

-- 4. Next read repopulates fresh price automatically
SELECT public.get_product_cached(1) AS refreshed_after_update;

-- 5. Start dynamic background TTL sweeper worker & sweep short-lived keys
SELECT redis_start_sweeper() > 0 AS sweeper_started;
SELECT redis_set('ephemeral:promo', 'flash20', 120) AS short_key_set;

DO $$
DECLARE
  i int;
BEGIN
  FOR i IN 1..50 LOOP
    EXIT WHEN NOT redis_exists('ephemeral:promo')
      AND (redis_stats()).sweeper_runs > 0;
    PERFORM pg_sleep(0.05);
  END LOOP;
END $$;

SELECT redis_sweeper_status() AS sweeper_running_status;
SELECT redis_info();

-- Cleanup demo objects and stop sweeper cleanly
SELECT redis_stop_sweeper() AS sweeper_stopped;
DROP TRIGGER IF EXISTS trg_demo_products_cache ON public.demo_products;
DROP FUNCTION IF EXISTS public.trg_invalidate_product_cache();
DROP FUNCTION IF EXISTS public.get_product_cached(int);
DROP TABLE IF EXISTS public.demo_products;
