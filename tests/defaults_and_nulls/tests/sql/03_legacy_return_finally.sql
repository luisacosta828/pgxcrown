\set VERBOSITY terse

SELECT test_legacy_return_int32_finally(42) AS ret_int32;
SELECT test_legacy_return_bool_finally(true) AS ret_bool;
SELECT test_legacy_return_float8_finally(3.25) AS ret_float8;
SELECT test_legacy_return_int16_finally(-12::int2) AS ret_int16;
SELECT test_legacy_return_uint32_finally(123456::oid) AS ret_uint32;
SELECT test_legacy_return_uint16_finally(1234::int2) AS ret_uint16;
SELECT test_legacy_return_float4_finally(1.5::float4) AS ret_float4;
SELECT test_legacy_return_cstring_finally('pgx') AS ret_cstring;
SELECT test_legacy_return_int32_bare(99) AS ret_bare_int32;
SELECT test_legacy_return_null_option(true, 7) IS NULL AS opt_null_true;
SELECT test_legacy_return_null_option(false, 7) AS opt_null_false;
SELECT test_legacy_return_null_bare() IS NULL AS opt_null_bare;
SELECT test_legacy_return_null_scalar(true, 21) IS NULL AS scalar_null_true;
SELECT test_legacy_return_null_scalar(false, 21) AS scalar_null_false;
SELECT test_legacy_return_nested_finally(55) AS ret_nested;
SELECT test_legacy_return_arc_destroy(10) AS ret_arc_destroy;
SELECT test_legacy_finally_count() AS legacy_finally_runs_11;
SELECT test_legacy_arc_destroy_count() AS legacy_arc_destroy_runs_1;
