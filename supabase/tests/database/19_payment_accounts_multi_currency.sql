-- Gate S0.6.4: local-only SQL/RLS coverage, never run against Cloud.
BEGIN;
SET LOCAL search_path = public, extensions, pg_temp;
SELECT plan(7);
DO $$ BEGIN
  IF current_database() <> 'postgres' OR current_user NOT IN ('postgres', 'supabase_admin')
  THEN RAISE EXCEPTION 'LOCAL_TEST_ONLY'; END IF;
END $$;

-- This isolated test uses fixture profiles from auth users created via a
-- separate SQL fixture to avoid dependence on an existing account.
INSERT INTO auth.users (
  id, instance_id, aud, role, email, encrypted_password, email_confirmed_at,
  raw_app_meta_data, raw_user_meta_data, created_at, updated_at
) VALUES
('94100000-0000-4000-8000-000000000001','00000000-0000-0000-0000-000000000000',
 'authenticated','authenticated','s064-teacher@crm-tests.invalid','!',now(),
 '{"provider":"email","providers":["email"]}','{}',now(),now()),
('94100000-0000-4000-8000-000000000002','00000000-0000-0000-0000-000000000000',
 'authenticated','authenticated','s064-student@crm-tests.invalid','!',now(),
 '{"provider":"email","providers":["email"]}','{}',now(),now());
UPDATE public.profiles SET role='teacher'::public.user_role
  WHERE id='94100000-0000-4000-8000-000000000001';
INSERT INTO public.teacher_students(teacher_id,student_id,is_active)
VALUES ('94100000-0000-4000-8000-000000000001','94100000-0000-4000-8000-000000000002',true);

INSERT INTO public.payment_accounts
(id,teacher_id,name,provider,account_type,currency,owner_type,is_active) VALUES
('94200000-0000-4000-8000-000000000001','94100000-0000-4000-8000-000000000001','UAH PE 1','bank','bank_account','UAH','pe',true),
('94200000-0000-4000-8000-000000000002','94100000-0000-4000-8000-000000000001','UAH PE 2','bank','bank_account','UAH','pe',true),
('94200000-0000-4000-8000-000000000003','94100000-0000-4000-8000-000000000001','EUR PE','bank','bank_account','EUR','pe',true),
('94200000-0000-4000-8000-000000000004','94100000-0000-4000-8000-000000000001','Personal UAH','bank','card','UAH','personal',true),
('94200000-0000-4000-8000-000000000005','94100000-0000-4000-8000-000000000001','Cash EUR','manual','cash','EUR','personal',true);
SELECT is((SELECT count(*)::int FROM public.payment_accounts WHERE teacher_id='94100000-0000-4000-8000-000000000001'),5,
  'Multiple currencies, PE accounts, personal card and cash coexist');
INSERT INTO public.teacher_payment_instructions(teacher_id,payment_account_id,currency,is_published)
VALUES
('94100000-0000-4000-8000-000000000001','94200000-0000-4000-8000-000000000001','UAH',true),
('94100000-0000-4000-8000-000000000001','94200000-0000-4000-8000-000000000002','UAH',true),
('94100000-0000-4000-8000-000000000001','94200000-0000-4000-8000-000000000003','EUR',true);
SELECT is((SELECT count(*)::int FROM public.teacher_payment_instructions WHERE currency='UAH' AND teacher_id='94100000-0000-4000-8000-000000000001'),2,
  'Two independently published UAH accounts');
SELECT throws_ok($$INSERT INTO public.teacher_payment_instructions(teacher_id,payment_account_id,currency,is_published)
VALUES ('94100000-0000-4000-8000-000000000001','94200000-0000-4000-8000-000000000004','UAH',true)$$,
 '23514', null, 'Publishing personal account rejected');
SELECT throws_ok($$INSERT INTO public.teacher_payment_instructions(teacher_id,payment_account_id,currency,is_published)
VALUES ('94100000-0000-4000-8000-000000000001','94200000-0000-4000-8000-000000000005','EUR',true)$$,
 '23514', null, 'Publishing cash rejected');
SELECT set_config('request.jwt.claim.sub','94100000-0000-4000-8000-000000000002',true);
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.teacher_payment_instructions),3,
  'Student sees only three published PE accounts');
RESET ROLE;
UPDATE public.payment_accounts SET is_active=false
WHERE id='94200000-0000-4000-8000-000000000002';
SET LOCAL ROLE authenticated;
SELECT is((SELECT count(*)::int FROM public.teacher_payment_instructions),2,
  'Archiving one account removes only its instruction from student view');
RESET ROLE;
SELECT throws_ok($$UPDATE public.payment_accounts SET owner_type='personal'
WHERE id='94200000-0000-4000-8000-000000000001'$$,
 '23514', null, 'Linked account classification cannot be changed');
SELECT * FROM finish();
ROLLBACK;
