-- Gate S0.7: run the same query before and immediately after the additive
-- schema migration, without application writes in between. Read-only output:
-- aggregate counts/hashes, migration version and group-table presence, no PII.
BEGIN TRANSACTION ISOLATION LEVEL REPEATABLE READ READ ONLY;
SET LOCAL TIME ZONE 'UTC';
DO $guard$
BEGIN
  IF current_setting('transaction_read_only') <> 'on' THEN
    RAISE EXCEPTION 'STOP: transaction is not read-only';
  END IF;
  IF current_database() <> 'postgres' OR current_user <> 'postgres' THEN
    RAISE EXCEPTION 'STOP: unexpected database or role';
  END IF;
END
$guard$;

WITH expected(name) AS (
  VALUES ('lessons'), ('recurring_lessons'), ('teacher_students'),
    ('teacher_settings'), ('student_lesson_rates'), ('student_billing_settings'),
    ('student_finance_transactions'), ('student_finance_balances'),
    ('payment_accounts'), ('teacher_payment_instructions'), ('payments'),
    ('payment_tax_accruals'), ('payment_reporting_values'),
    ('payment_corrections'), ('payment_cancellations'), ('payment_transfers'),
    ('teacher_tax_profiles'), ('teacher_tax_parameters'), ('finance_nbu_exchange_rates'),
    ('student_financial_access_state')
), records(name, payload) AS (
  -- Exclude only the additive columns, absent before the migration.
  SELECT 'lessons', to_jsonb(t) - ARRAY['lesson_kind','group_id','group_rate_version_id',
    'group_timezone','group_standard_amount_minor','group_currency','group_tiers_snapshot',
    'group_revision','group_edit_version']::text[] FROM public.lessons t
  UNION ALL SELECT 'recurring_lessons', to_jsonb(t) - ARRAY['lesson_kind','group_id']::text[] FROM public.recurring_lessons t
  UNION ALL SELECT 'teacher_students', to_jsonb(t) FROM public.teacher_students t
  UNION ALL SELECT 'teacher_settings', to_jsonb(t) FROM public.teacher_settings t
  UNION ALL SELECT 'student_lesson_rates', to_jsonb(t) FROM public.student_lesson_rates t
  UNION ALL SELECT 'student_billing_settings', to_jsonb(t) FROM public.student_billing_settings t
  UNION ALL SELECT 'student_finance_transactions', to_jsonb(t) - 'group_settlement_item_id' FROM public.student_finance_transactions t
  UNION ALL SELECT 'student_finance_balances', to_jsonb(t) FROM public.student_finance_balances t
  UNION ALL SELECT 'payment_accounts', to_jsonb(t) FROM public.payment_accounts t
  UNION ALL SELECT 'teacher_payment_instructions', to_jsonb(t) FROM public.teacher_payment_instructions t
  UNION ALL SELECT 'payments', to_jsonb(t) FROM public.payments t
  UNION ALL SELECT 'payment_tax_accruals', to_jsonb(t) FROM public.payment_tax_accruals t
  UNION ALL SELECT 'payment_reporting_values', to_jsonb(t) FROM public.payment_reporting_values t
  UNION ALL SELECT 'payment_corrections', to_jsonb(t) FROM public.payment_corrections t
  UNION ALL SELECT 'payment_cancellations', to_jsonb(t) FROM public.payment_cancellations t
  UNION ALL SELECT 'payment_transfers', to_jsonb(t) FROM public.payment_transfers t
  UNION ALL SELECT 'teacher_tax_profiles', to_jsonb(t) FROM public.teacher_tax_profiles t
  UNION ALL SELECT 'teacher_tax_parameters', to_jsonb(t) FROM public.teacher_tax_parameters t
  UNION ALL SELECT 'finance_nbu_exchange_rates', to_jsonb(t) FROM public.finance_nbu_exchange_rates t
  UNION ALL SELECT 'student_financial_access_state', to_jsonb(t) FROM public.student_financial_access_state t
), fingerprints AS (
  SELECT e.name, count(r.payload) AS row_count,
    encode(sha256(convert_to(coalesce(string_agg(r.payload::text, E'\n'
      ORDER BY r.payload::text COLLATE "C"), ''), 'UTF8')), 'hex') AS sha256
  FROM expected e LEFT JOIN records r ON r.name=e.name
  GROUP BY e.name
), group_tables(name) AS (
  VALUES ('lesson_groups'), ('group_memberships'), ('group_rate_versions'), ('group_rate_tiers'),
    ('lesson_participants'), ('student_lesson_reservations'), ('group_settlement_revisions'),
    ('group_settlement_items'), ('student_group_finance_references')
)
SELECT jsonb_build_object(
  'snapshot', 's07_upgrade',
  'captured_at', now(),
  'migration_count', (SELECT count(*) FROM supabase_migrations.schema_migrations),
  'latest_version', (SELECT max(version) FROM supabase_migrations.schema_migrations),
  'group_tables', (SELECT jsonb_object_agg(name,to_regclass('public.'||name) IS NOT NULL) FROM group_tables),
  'legacy_fingerprints', (SELECT jsonb_object_agg(name,
    jsonb_build_object('rows',row_count,'sha256',sha256)) FROM fingerprints)
) AS s07_snapshot;

COMMIT;
