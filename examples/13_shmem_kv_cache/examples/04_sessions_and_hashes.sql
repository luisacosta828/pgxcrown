-- =============================================================================
-- Example 04: User Sessions & Shopping Carts using KV Hashes
-- =============================================================================
-- Demonstrates HSET, HGET, HEXISTS, HINCRBY, HLEN, HGETALL, HDEL with TTL.

SELECT kv_flushall();

-- Store session fields with a 60-second TTL
SELECT kv_hset('sess:u42', 'user_id', '42', 60000)  AS new_user_id;
SELECT kv_hset('sess:u42', 'role', 'admin', 60000)  AS new_role;
SELECT kv_hset('sess:u42', 'theme', 'dark', 60000)  AS new_theme;
SELECT kv_hset('sess:u42', 'theme', 'light', 60000) AS updated_theme_returns_false;

-- Atomic per-field counters on a shopping cart hash
SELECT kv_hincrby('cart:u42', 'sku_laptop', 1) AS qty_laptop_1;
SELECT kv_hincrby('cart:u42', 'sku_laptop', 2) AS qty_laptop_3;
SELECT kv_hincrby('cart:u42', 'sku_mouse', 1)  AS qty_mouse_1;

SELECT
  kv_hget('sess:u42', 'role')     AS session_role,
  kv_hexists('sess:u42', 'theme') AS has_theme,
  kv_hlen('sess:u42')             AS session_field_count;

SELECT field, value FROM kv_hgetall('sess:u42');
SELECT field, value FROM kv_hgetall('cart:u42');

SELECT kv_hdel('cart:u42', 'sku_mouse') AS removed_mouse;
SELECT kv_hlen('cart:u42')              AS remaining_cart_items;
