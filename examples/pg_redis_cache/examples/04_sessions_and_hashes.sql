-- =============================================================================
-- Example 04: User Sessions & Shopping Carts using Redis Hashes
-- =============================================================================
-- Demonstrates HSET, HGET, HEXISTS, HINCRBY, HLEN, HGETALL, HDEL with TTL.

SELECT redis_flushall();

-- Store session fields with a 60-second TTL
SELECT redis_hset('sess:u42', 'user_id', '42', 60000)  AS new_user_id;
SELECT redis_hset('sess:u42', 'role', 'admin', 60000)  AS new_role;
SELECT redis_hset('sess:u42', 'theme', 'dark', 60000)  AS new_theme;
SELECT redis_hset('sess:u42', 'theme', 'light', 60000) AS updated_theme_returns_false;

-- Atomic per-field counters on a shopping cart hash
SELECT redis_hincrby('cart:u42', 'sku_laptop', 1) AS qty_laptop_1;
SELECT redis_hincrby('cart:u42', 'sku_laptop', 2) AS qty_laptop_3;
SELECT redis_hincrby('cart:u42', 'sku_mouse', 1)  AS qty_mouse_1;

SELECT
  redis_hget('sess:u42', 'role')     AS session_role,
  redis_hexists('sess:u42', 'theme') AS has_theme,
  redis_hlen('sess:u42')             AS session_field_count;

SELECT field, value FROM redis_hgetall('sess:u42');
SELECT field, value FROM redis_hgetall('cart:u42');

SELECT redis_hdel('cart:u42', 'sku_mouse') AS removed_mouse;
SELECT redis_hlen('cart:u42')              AS remaining_cart_items;
