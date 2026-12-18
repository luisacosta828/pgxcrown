\set VERBOSITY terse

SELECT test_option_return_finally(true) IS NULL AS opt_is_null;
SELECT test_option_return_finally(false) AS opt_is_present;
SELECT test_option_finally_count() AS finally_runs_2;
SELECT test_format_float(100.0 / 3.0, 2) AS formatted_pct;
