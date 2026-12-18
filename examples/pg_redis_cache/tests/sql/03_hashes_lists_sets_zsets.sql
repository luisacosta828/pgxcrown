\set VERBOSITY terse

SELECT redis_flushall();

-- 1. Hashes
SELECT redis_hset('sess:1', 'user', 'alice', 5000) AS hset_new;
SELECT redis_hset('sess:1', 'role', 'admin', 5000) AS hset_role;
SELECT redis_hset('sess:1', 'role', 'owner', 5000) AS hset_update;
SELECT redis_hincrby('sess:1', 'logins', 1)        AS hincr_1;
SELECT redis_hincrby('sess:1', 'logins', 4)        AS hincr_5;
SELECT redis_hget('sess:1', 'role')                AS role_val;
SELECT redis_hget('sess:1', 'missing') IS NULL     AS missing_hash_null;
SELECT redis_hexists('sess:1', 'user')             AS hexists_user;
SELECT redis_hlen('sess:1')                        AS hlen_3;
SELECT field, value FROM redis_hgetall('sess:1');
SELECT redis_hdel('sess:1', 'user')                AS hdel_user;
SELECT redis_hlen('sess:1')                        AS hlen_2;

-- 2. Lists
SELECT redis_rpush('q:jobs', 'b') AS len1;
SELECT redis_rpush('q:jobs', 'c') AS len2;
SELECT redis_lpush('q:jobs', 'a') AS len3;
SELECT redis_llen('q:jobs')       AS list_len;
SELECT item FROM redis_lrange('q:jobs', 0, -1) AS t(item);
SELECT item FROM redis_lrange('q:jobs', -2, -1) AS t(item);
SELECT redis_lpop('q:jobs') AS lpop_a, redis_rpop('q:jobs') AS rpop_c, redis_lpop('q:jobs') AS lpop_b, redis_lpop('q:jobs') AS lpop_empty;
SELECT redis_llen('q:jobs') AS list_len_empty;

-- 3. Sets
SELECT redis_sadd('set:tags', 'nim') AS add_nim, redis_sadd('set:tags', 'postgres') AS add_pg, redis_sadd('set:tags', 'nim') AS dup_nim;
SELECT redis_scard('set:tags') AS scard_2, redis_sismember('set:tags', 'nim') AS is_nim, redis_sismember('set:tags', 'go') AS is_go;
SELECT member FROM redis_smembers('set:tags') AS t(member);
SELECT redis_srem('set:tags', 'nim') AS rem_nim;
SELECT redis_scard('set:tags') AS scard_1;

-- 4. Sorted Sets
SELECT redis_zadd('z:lb', 100.0, 'alice') AS zadd_a, redis_zadd('z:lb', 200.0, 'bob') AS zadd_b, redis_zadd('z:lb', 200.0, 'aaron') AS zadd_aaron;
SELECT redis_zincrby('z:lb', 150.0, 'alice') AS alice_250;
SELECT redis_zscore('z:lb', 'alice') AS score_alice, redis_zscore('z:lb', 'nope') IS NULL AS score_missing_null;
SELECT redis_zcard('z:lb') AS zcard_3, redis_zrank('z:lb', 'alice', true) AS alice_rev_rank, redis_zrank('z:lb', 'aaron', false) AS aaron_asc_rank;
SELECT rank, member, score FROM redis_zrevrange('z:lb', 0, -1);
SELECT rank, member, score FROM redis_zrange('z:lb', 0, 1);
SELECT redis_zrem('z:lb', 'bob') AS zrem_bob;
SELECT redis_zcard('z:lb') AS zcard_2;
