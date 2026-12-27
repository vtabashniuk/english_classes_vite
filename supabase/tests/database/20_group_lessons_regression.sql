-- Gate S0.7: local synthetic fixture. NEVER run against a linked database.
begin;
set local search_path=public,extensions,pg_temp;
select plan(79);
do $$ begin
 if current_database()<>'postgres' or current_user not in ('postgres','supabase_admin') then
  raise exception 'LOCAL_TEST_ONLY';
 end if;
end $$;
insert into auth.users(id,instance_id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
select ('70700000-0000-4000-8000-00000000000'||n)::uuid,'00000000-0000-0000-0000-000000000000',
 'authenticated','authenticated','s07.'||n||'@crm-tests.invalid','!',now(),
 '{"provider":"email","providers":["email"]}','{"role":"student"}',now(),now()
from generate_series(1,5) n;
update public.profiles set role='teacher' where id in ('70700000-0000-4000-8000-000000000001','70700000-0000-4000-8000-000000000002');
insert into public.teacher_students(teacher_id,student_id) values
 ('70700000-0000-4000-8000-000000000001','70700000-0000-4000-8000-000000000003'),
 ('70700000-0000-4000-8000-000000000001','70700000-0000-4000-8000-000000000004'),
 ('70700000-0000-4000-8000-000000000002','70700000-0000-4000-8000-000000000005');
insert into public.teacher_settings(teacher_id) values
 ('70700000-0000-4000-8000-000000000001'),('70700000-0000-4000-8000-000000000002');
select set_config('crm_test.s07_today',public.get_teacher_local_date('70700000-0000-4000-8000-000000000001')::text,true);
select set_config('crm_test.s07_monday',(current_date+((1-extract(isodow from current_date)::integer+7)%7)+28)::text,true);
select set_config('request.jwt.claim.sub','70700000-0000-4000-8000-000000000001',true);
set local role authenticated;
select ok(public.is_teacher(),'teacher A');
select ok(length(set_config('crm_test.s07_group',public.create_lesson_group('S07 Pair fixture')::text,true))=36,'create group');
select throws_ok($$select public.set_group_membership(current_setting('crm_test.s07_group')::uuid,'70700000-0000-4000-8000-000000000005',current_setting('crm_test.s07_monday')::date,true)$$,'P0001','STUDENT_NOT_FOUND','cannot add another teacher student');
select lives_ok($$select public.set_group_membership(current_setting('crm_test.s07_group')::uuid,'70700000-0000-4000-8000-000000000003',current_setting('crm_test.s07_today')::date,true)$$,'membership A');
select lives_ok($$select public.set_group_membership(current_setting('crm_test.s07_group')::uuid,'70700000-0000-4000-8000-000000000004',current_setting('crm_test.s07_today')::date,true)$$,'membership B');
select lives_ok($$select public.set_group_rate(current_setting('crm_test.s07_group')::uuid,current_setting('crm_test.s07_today')::date,'EUR',900,'{"1":1200}')$$,'pair standard price 900, tier 1 1200');
select ok(length(set_config('crm_test.s07_lesson',public.create_group_lesson(current_setting('crm_test.s07_group')::uuid,current_setting('crm_test.s07_monday')::date,'10:00','https://meet.example.invalid/s07')::text,true))=36,'one shared group lesson');
select is((select count(*)::integer from public.lessons where teacher_id=auth.uid()),1,'one calendar row not two');
select is((select lesson_kind from public.lessons where id=current_setting('crm_test.s07_lesson')::uuid),'group','kind discriminator');
select is((select count(*)::integer from public.lesson_participants where lesson_id=current_setting('crm_test.s07_lesson')::uuid and attendance_status='expected'),2,'two expected participants');
select is((public.get_teacher_group_lesson_detail(current_setting('crm_test.s07_lesson')::uuid)->'lesson'->>'group_standard_amount_minor')::bigint,900::bigint,'teacher DTO snapshot');
select throws_ok($$select public.set_lesson_outcome(current_setting('crm_test.s07_lesson')::uuid,'completed')$$,'P0001','GROUP_LESSON_REQUIRES_GROUP_RPC','legacy outcome cannot mutate group');
select throws_ok($$select public.create_lesson('70700000-0000-4000-8000-000000000003',current_setting('crm_test.s07_monday')::date,'10:00',null)$$,'P0001','LESSON_TIME_CONFLICT','individual cannot overlap group');
select is((public.get_group_aware_finance_summary('70700000-0000-4000-8000-000000000003')->>'referenceAmountMinor')::bigint,900::bigint,'group-only reference');
select is((public.get_group_aware_finance_summary('70700000-0000-4000-8000-000000000003')->>'referenceCurrency'),'EUR','reference currency');
select ok(not has_table_privilege('authenticated','public.student_lesson_reservations','SELECT'),'reservation projection private');
select ok(not has_function_privilege('authenticated','public.group_refresh_roster(uuid)','EXECUTE'),'internal mutation private');
select ok(not has_table_privilege('authenticated','public.group_settlement_items','INSERT'),'no direct settlement write');
select ok(not has_function_privilege('anon','public.create_group_lesson(uuid,date,time,text)','EXECUTE'),'anon cannot schedule');
select set_config('request.jwt.claim.sub','70700000-0000-4000-8000-000000000003',true);
select is((select count(*)::integer from public.lesson_participants),0,'student cannot read raw roster');
select is((select count(*)::integer from public.list_my_group_lessons(now(),now()+interval '90 days') where lesson_id=current_setting('crm_test.s07_lesson')::uuid),1,'student sees only own occurrence');
select throws_ok($$select public.get_teacher_group_lesson_detail(current_setting('crm_test.s07_lesson')::uuid)$$,'P0001','TEACHER_REQUIRED','student cannot read teacher DTO');
select set_config('request.jwt.claim.sub','70700000-0000-4000-8000-000000000005',true);
select is((select count(*)::integer from public.list_my_group_lessons(now(),now()+interval '90 days')),0,'unrelated student sees no group');
select set_config('request.jwt.claim.sub','70700000-0000-4000-8000-000000000002',true);
select is((select count(*)::integer from public.lesson_groups),0,'teacher B cannot read group A');
select throws_ok($$select public.get_teacher_group_lesson_detail(current_setting('crm_test.s07_lesson')::uuid)$$,'P0001','GROUP_LESSON_NOT_FOUND','teacher B cannot access detail');

-- Time manipulation is fixture-only; no production RPC can move a lesson into the past.
reset role;
select is((select count(*)::integer from public.student_lesson_reservations where lesson_id=current_setting('crm_test.s07_lesson')::uuid),2,'two learner reservations');
update public.lessons set starts_at=now()-interval '3 hours',ends_at=now()-interval '130 minutes'
 where id=current_setting('crm_test.s07_lesson')::uuid;
select set_config('request.jwt.claim.sub','70700000-0000-4000-8000-000000000001',true);
set local role authenticated;
select set_config('crm_test.s07_attendance',(select jsonb_agg(jsonb_build_object('participantId',id,'status','present') order by id)::text
 from public.lesson_participants where lesson_id=current_setting('crm_test.s07_lesson')::uuid),true);
select set_config('crm_test.s07_edit',(public.preview_group_settlement(current_setting('crm_test.s07_lesson')::uuid,'completed',current_setting('crm_test.s07_attendance')::jsonb)->>'editVersion'),true);
select is((public.preview_group_settlement(current_setting('crm_test.s07_lesson')::uuid,'completed',current_setting('crm_test.s07_attendance')::jsonb)->>'totalMinor')::bigint,1800::bigint,'preview both present');
select throws_ok($$select public.preview_group_settlement(current_setting('crm_test.s07_lesson')::uuid,'completed','[]')$$,'P0001','GROUP_ATTENDANCE_INCOMPLETE','incomplete roster rejected');
select ok(length(set_config('crm_test.s07_revision',public.finalize_group_settlement(current_setting('crm_test.s07_lesson')::uuid,0,current_setting('crm_test.s07_edit')::bigint,'70700000-0000-4000-8000-000000000101','completed',current_setting('crm_test.s07_attendance')::jsonb)::text,true))=36,'first settlement');
select is(public.finalize_group_settlement(current_setting('crm_test.s07_lesson')::uuid,0,current_setting('crm_test.s07_edit')::bigint,'70700000-0000-4000-8000-000000000101','completed',current_setting('crm_test.s07_attendance')::jsonb),current_setting('crm_test.s07_revision')::uuid,'same key same payload idempotent');
select throws_ok($$select public.finalize_group_settlement(current_setting('crm_test.s07_lesson')::uuid,0,current_setting('crm_test.s07_edit')::bigint,'70700000-0000-4000-8000-000000000101','completed',current_setting('crm_test.s07_attendance')::jsonb,'other reason')$$,'P0001','GROUP_IDEMPOTENCY_KEY_REUSED','same key changed payload rejected');
select is((select count(*)::integer from public.student_finance_transactions where lesson_id=current_setting('crm_test.s07_lesson')::uuid and transaction_type='lesson_charge'),2,'two root charges on shared occurrence');
select is((select sum(amount_minor)::bigint from public.student_finance_transactions where teacher_id=auth.uid()),-1800::bigint,'sum debits');
select set_config('crm_test.s07_one',(select jsonb_agg(jsonb_build_object('participantId',id,'status',case when student_id='70700000-0000-4000-8000-000000000003' then 'present' else 'absent' end) order by id)::text from public.lesson_participants where lesson_id=current_setting('crm_test.s07_lesson')::uuid),true);
select set_config('crm_test.s07_edit2',public.preview_group_settlement(current_setting('crm_test.s07_lesson')::uuid,'completed',current_setting('crm_test.s07_one')::jsonb)->>'editVersion',true);
select is((public.preview_group_settlement(current_setting('crm_test.s07_lesson')::uuid,'completed',current_setting('crm_test.s07_one')::jsonb)->>'totalMinor')::bigint,1200::bigint,'one present tier and no absent charge');
select throws_ok($$select public.finalize_group_settlement(current_setting('crm_test.s07_lesson')::uuid,0,current_setting('crm_test.s07_edit2')::bigint,'70700000-0000-4000-8000-000000000102','completed',current_setting('crm_test.s07_one')::jsonb,'correction')$$,'P0001','GROUP_SETTLEMENT_STALE','stale revision rejected');
select lives_ok($$select public.finalize_group_settlement(current_setting('crm_test.s07_lesson')::uuid,1,current_setting('crm_test.s07_edit2')::bigint,'70700000-0000-4000-8000-000000000102','completed',current_setting('crm_test.s07_one')::jsonb,'attendance correction')$$,'correction changes both active charge states');
select is((select sum(amount_minor)::bigint from public.student_finance_transactions where student_id='70700000-0000-4000-8000-000000000003'),-1200::bigint,'present student net -12 EUR');
select is((select sum(amount_minor)::bigint from public.student_finance_transactions where student_id='70700000-0000-4000-8000-000000000004'),0::bigint,'absent student net zero');
select is((select count(*)::integer from public.student_finance_transactions where teacher_id=auth.uid() and transaction_type='reversal'),2,'two reversals retained');
select set_config('crm_test.s07_comp',(select jsonb_agg(jsonb_build_object('participantId',id,'status',case when student_id='70700000-0000-4000-8000-000000000003' then 'present' else 'absent' end) || case when student_id='70700000-0000-4000-8000-000000000004' then '{"compensationMinor":600,"reason":"manual late absence"}'::jsonb else '{}'::jsonb end order by id)::text from public.lesson_participants where lesson_id=current_setting('crm_test.s07_lesson')::uuid),true);
select set_config('crm_test.s07_edit3',public.preview_group_settlement(current_setting('crm_test.s07_lesson')::uuid,'completed',current_setting('crm_test.s07_comp')::jsonb)->>'editVersion',true);
select lives_ok($$select public.finalize_group_settlement(current_setting('crm_test.s07_lesson')::uuid,2,current_setting('crm_test.s07_edit3')::bigint,'70700000-0000-4000-8000-000000000103','completed',current_setting('crm_test.s07_comp')::jsonb,'optional compensation')$$,'explicit absent compensation');
select is((select sum(amount_minor)::bigint from public.student_finance_transactions where student_id='70700000-0000-4000-8000-000000000004'),-600::bigint,'manual compensation balance');
select is((select count(*)::integer from public.student_finance_transactions where teacher_id=auth.uid() and transaction_type='reversal'),2,'unchanged tuition root retained');
select is((select count(*)::integer from public.group_settlement_revisions where lesson_id=current_setting('crm_test.s07_lesson')::uuid),3,'immutable revision chain');
select is((select count(*)::integer from public.student_finance_transactions where teacher_id=auth.uid() and transaction_type='payment'),0,'no cash payment fabricated');
select is((select count(*)::integer from public.group_settlement_items i join public.group_settlement_revisions r on r.id=i.revision_id where r.lesson_id=current_setting('crm_test.s07_lesson')::uuid and r.revision=3 and i.charge_kind='absence_compensation'),1,'compensation classified');

-- Test recurrence, cancellation and worker idempotency without editing past history.
select ok(length(set_config('crm_test.s07_series',(select recurring_lesson_id::text from public.create_group_recurring_series(current_setting('crm_test.s07_group')::uuid,1::smallint,'12:00',current_setting('crm_test.s07_monday')::date,current_setting('crm_test.s07_monday')::date+7)),true))=36,'weekly series');
select is((select count(*)::integer from public.lessons where recurring_lesson_id=current_setting('crm_test.s07_series')::uuid),2,'two recurring shared occurrences');
select set_config('crm_test.s07_occurrence',(select id::text from public.lessons where recurring_lesson_id=current_setting('crm_test.s07_series')::uuid order by starts_at limit 1),true);
select lives_ok($$select public.cancel_group_lesson(current_setting('crm_test.s07_occurrence')::uuid,'70700000-0000-4000-8000-000000000104','fixture cancellation')$$,'cancel group occurrence');
select is((select status::text from public.lessons where id=current_setting('crm_test.s07_occurrence')::uuid),'cancelled','shared occurrence cancelled');
select is((select count(*)::integer from public.student_finance_transactions where lesson_id=current_setting('crm_test.s07_occurrence')::uuid),0,'cancellation no charge');
-- Mixed/multiple-group reference, explicit selection, opt-out, date-effective refresh.
select ok(length(set_config('crm_test.s07_group2',public.create_lesson_group('S07 Other group')::text,true))=36,'second independent group');
select lives_ok($$select public.set_group_membership(current_setting('crm_test.s07_group2')::uuid,'70700000-0000-4000-8000-000000000003',current_setting('crm_test.s07_today')::date,true)$$,'student can join another group');
select lives_ok($$select public.set_group_membership(current_setting('crm_test.s07_group2')::uuid,'70700000-0000-4000-8000-000000000004',current_setting('crm_test.s07_today')::date,true)$$,'second group also has two members');
select lives_ok($$select public.set_group_rate(current_setting('crm_test.s07_group2')::uuid,current_setting('crm_test.s07_today')::date,'UAH',42500,'{}')$$,'independent group tariff and currency');
select is((public.get_group_aware_finance_summary('70700000-0000-4000-8000-000000000003')->>'referenceMissing')::boolean,true,'ambiguous multiple groups require explicit reference');
select lives_ok($$select public.set_student_group_finance_reference('70700000-0000-4000-8000-000000000003',current_setting('crm_test.s07_group')::uuid)$$,'teacher chooses reference group');
select is(public.get_group_aware_finance_summary('70700000-0000-4000-8000-000000000003')->>'referenceCurrency','EUR','explicit choice preserves target group currency');
select ok(length(set_config('crm_test.s07_future',public.create_group_lesson(current_setting('crm_test.s07_group2')::uuid,current_setting('crm_test.s07_monday')::date,'14:00',null)::text,true))=36,'future event for opt-out');
select set_config('request.jwt.claim.sub','70700000-0000-4000-8000-000000000004',true);
select is(public.opt_out_group_lesson(current_setting('crm_test.s07_future')::uuid,'fixture early notice'),'excused_early','student opts out only own participation');
select set_config('request.jwt.claim.sub','70700000-0000-4000-8000-000000000001',true);
select is((select count(*)::integer from public.lesson_participants where lesson_id=current_setting('crm_test.s07_future')::uuid and attendance_status='expected'),1,'other member unchanged');
select is((select status::text from public.lessons where id=current_setting('crm_test.s07_future')::uuid),'scheduled','opt-out does not cancel group');
select lives_ok($$select public.set_group_rate(current_setting('crm_test.s07_group2')::uuid,current_setting('crm_test.s07_monday')::date,'UAH',50000,'{}')$$,'future tariff revision');
select is((public.get_teacher_group_lesson_detail(current_setting('crm_test.s07_future')::uuid)->'lesson'->>'group_standard_amount_minor')::bigint,50000::bigint,'eligible future snapshot refreshed');
select is((public.get_teacher_group_lesson_detail(current_setting('crm_test.s07_lesson')::uuid)->'lesson'->>'group_standard_amount_minor')::bigint,900::bigint,'past group snapshot unchanged');
select lives_ok($$select public.move_group_lesson(current_setting('crm_test.s07_future')::uuid,current_setting('crm_test.s07_monday')::date+1,'14:00',null)$$,'group move');
select is((select count(*)::integer from public.lesson_participants where lesson_id=current_setting('crm_test.s07_future')::uuid and attendance_status='excused_early'),1,'opt-out preserved after move');
reset role;
select is((select count(*)::integer from public.student_lesson_reservations where lesson_id=current_setting('crm_test.s07_future')::uuid),1,'only remaining participant holds reservation');
select ok((select opted_out_at is not null and opt_out_free_hours is not null and opt_out_lesson_starts_at is not null from public.lesson_participants where lesson_id=current_setting('crm_test.s07_future')::uuid and attendance_status='excused_early'),'opt-out policy snapshot immutable by move');
-- Run outcome worker twice on an ended group (test clock fixture only).
update public.lessons set starts_at=now()-interval '5 hours',ends_at=now()-interval '250 minutes' where id=current_setting('crm_test.s07_future')::uuid;
select lives_ok('select public.process_lesson_outcome_automation()','outcome worker first run');
select lives_ok('select public.process_lesson_outcome_automation()','outcome worker repeat');
select is((select status::text from public.lessons where id=current_setting('crm_test.s07_future')::uuid),'scheduled','group awaits explicit outcome');
select is((select count(*)::integer from public.notifications where lesson_id=current_setting('crm_test.s07_future')::uuid and data->>'groupEventKey'=current_setting('crm_test.s07_future')||':outcomeRequired'),1,'deduplicated outcome reminder');
select is((select count(*)::integer from public.student_finance_transactions where lesson_id=current_setting('crm_test.s07_future')::uuid),0,'automation never charges group');
select set_config('request.jwt.claim.sub','70700000-0000-4000-8000-000000000001',true);
set local role authenticated;
select set_config('crm_test.s07_missed',(select jsonb_agg(jsonb_build_object('participantId',id,'status',case when attendance_status='expected' then 'absent' else attendance_status end) order by id)::text from public.lesson_participants where lesson_id=current_setting('crm_test.s07_future')::uuid),true);
select is((public.preview_group_settlement(current_setting('crm_test.s07_future')::uuid,'missed',current_setting('crm_test.s07_missed')::jsonb)->>'totalMinor')::bigint,0::bigint,'zero present and no compensation means zero');
select lives_ok($$select public.finalize_group_settlement(current_setting('crm_test.s07_future')::uuid,0,(public.preview_group_settlement(current_setting('crm_test.s07_future')::uuid,'missed',current_setting('crm_test.s07_missed')::jsonb)->>'editVersion')::bigint,'70700000-0000-4000-8000-000000000105','missed',current_setting('crm_test.s07_missed')::jsonb)$$,'manual missed outcome');
select is((select count(*)::integer from public.student_finance_transactions where lesson_id=current_setting('crm_test.s07_future')::uuid),0,'zero-value settlement creates no ledger row');
reset role;
select is((select count(*)::integer from public.student_lesson_reservations where lesson_id=current_setting('crm_test.s07_occurrence')::uuid),0,'cancel releases all participant reservations');
select throws_ok($$update public.group_settlement_revisions set reason='tampered' where lesson_id=current_setting('crm_test.s07_lesson')::uuid$$,'P0001','GROUP_HISTORY_IMMUTABLE','history immutable even for postgres');
-- Force all deferred attribution and reconciliation checks before rollback.
select lives_ok('SET CONSTRAINTS ALL IMMEDIATE','deferred FK and reference reconciliation valid');
select * from finish();
rollback;
