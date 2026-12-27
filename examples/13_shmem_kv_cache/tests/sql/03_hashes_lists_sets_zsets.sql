\set VERBOSITY terse

SELECT kv_flushall();

-- 1. Hashes
SELECT kv_hset('sess:1', 'user', 'alice', 5000) AS hset_new;
SELECT kv_hset('sess:1', 'role', 'admin', 5000) AS hset_role;
SELECT kv_hset('sess:1', 'role', 'owner', 5000) AS hset_update;
SELECT kv_hincrby('sess:1', 'logins', 1)        AS hincr_1;
SELECT kv_hincrby('sess:1', 'logins', 4)        AS hincr_5;
SELECT kv_hget('sess:1', 'role')                AS role_val;
SELECT kv_hget('sess:1', 'missing') IS NULL     AS missing_hash_null;
SELECT kv_hexists('sess:1', 'user')             AS hexists_user;
SELECT kv_hlen('sess:1')                        AS hlen_3;
SELECT field, value FROM kv_hgetall('sess:1');
SELECT kv_hdel('sess:1', 'user')                AS hdel_user;
SELECT kv_hlen('sess:1')                        AS hlen_2;

-- 2. Lists
SELECT kv_rpush('q:jobs', 'b') AS len1;
SELECT kv_rpush('q:jobs', 'c') AS len2;
SELECT kv_lpush('q:jobs', 'a') AS len3;
SELECT kv_llen('q:jobs')       AS list_len;
SELECT item FROM kv_lrange('q:jobs', 0, -1) AS t(item);
SELECT item FROM kv_lrange('q:jobs', -2, -1) AS t(item);
SELECT kv_lpop('q:jobs') AS lpop_a, kv_rpop('q:jobs') AS rpop_c, kv_lpop('q:jobs') AS lpop_b, kv_lpop('q:jobs') AS lpop_empty;
SELECT kv_llen('q:jobs') AS list_len_empty;

-- 3. Sets
SELECT kv_sadd('set:tags', 'nim') AS add_nim, kv_sadd('set:tags', 'postgres') AS add_pg, kv_sadd('set:tags', 'nim') AS dup_nim;
SELECT kv_scard('set:tags') AS scard_2, kv_sismember('set:tags', 'nim') AS is_nim, kv_sismember('set:tags', 'go') AS is_go;
SELECT member FROM kv_smembers('set:tags') AS t(member);
SELECT kv_srem('set:tags', 'nim') AS rem_nim;
SELECT kv_scard('set:tags') AS scard_1;

-- 4. Sorted Sets
SELECT kv_zadd('z:lb', 100.0, 'alice') AS zadd_a, kv_zadd('z:lb', 200.0, 'bob') AS zadd_b, kv_zadd('z:lb', 200.0, 'aaron') AS zadd_aaron;
SELECT kv_zincrby('z:lb', 150.0, 'alice') AS alice_250;
SELECT kv_zscore('z:lb', 'alice') AS score_alice, kv_zscore('z:lb', 'nope') IS NULL AS score_missing_null;
SELECT kv_zcard('z:lb') AS zcard_3, kv_zrank('z:lb', 'alice', true) AS alice_rev_rank, kv_zrank('z:lb', 'aaron', false) AS aaron_asc_rank;
SELECT rank, member, score FROM kv_zrevrange('z:lb', 0, -1);
SELECT rank, member, score FROM kv_zrange('z:lb', 0, 1);
SELECT kv_zrem('z:lb', 'bob') AS zrem_bob;
SELECT kv_zcard('z:lb') AS zcard_2;
