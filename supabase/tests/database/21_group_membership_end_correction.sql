-- Local/disposable pgTAP only. Never run against the linked Cloud DB.
begin;
set local search_path=public,extensions,pg_temp;
select plan(27);
do $$ begin
 if current_database()<>'postgres' or current_user not in ('postgres','supabase_admin') then
  raise exception 'LOCAL_TEST_ONLY';
 end if;
end $$;
select ok(not has_function_privilege('anon','public.correct_group_membership_end(uuid,date,date)','EXECUTE'),'anon cannot execute correction');
select ok(has_function_privilege('authenticated','public.correct_group_membership_end(uuid,date,date)','EXECUTE'),'authenticated RPC entry point');

insert into auth.users(id,instance_id,aud,role,email,encrypted_password,email_confirmed_at,raw_app_meta_data,raw_user_meta_data,created_at,updated_at)
select ('70710000-0000-4000-8000-00000000000'||n)::uuid,'00000000-0000-0000-0000-000000000000',
 'authenticated','authenticated','s07a.'||n||'@crm-tests.invalid','!',now(),
 '{"provider":"email","providers":["email"]}','{"role":"student"}',now(),now()
from generate_series(1,4) n;
update public.profiles set role='teacher' where id in ('70710000-0000-4000-8000-000000000001','70710000-0000-4000-8000-000000000002');
insert into public.teacher_students(teacher_id,student_id) values
 ('70710000-0000-4000-8000-000000000001','70710000-0000-4000-8000-000000000003'),
 ('70710000-0000-4000-8000-000000000001','70710000-0000-4000-8000-000000000004');
insert into public.teacher_settings(teacher_id) values
 ('70710000-0000-4000-8000-000000000001'),('70710000-0000-4000-8000-000000000002');
select set_config('crm_test.s07a_today',public.get_teacher_local_date('70710000-0000-4000-8000-000000000001')::text,true);
select set_config('crm_test.s07a_monday',(current_date+((1-extract(isodow from current_date)::integer+7)%7)+28)::text,true);
select set_config('request.jwt.claim.sub','70710000-0000-4000-8000-000000000001',true);
set local role authenticated;

select ok(length(set_config('crm_test.s07a_group',public.create_lesson_group('S07-A End correction fixture')::text,true))=36,'create group');
select ok(length(set_config('crm_test.s07a_member',public.set_group_membership(current_setting('crm_test.s07a_group')::uuid,'70710000-0000-4000-8000-000000000003',current_setting('crm_test.s07a_today')::date,true)::text,true))=36,'member A with stable id');
select ok(length(set_config('crm_test.s07a_member_b',public.set_group_membership(current_setting('crm_test.s07a_group')::uuid,'70710000-0000-4000-8000-000000000004',current_setting('crm_test.s07a_today')::date,true)::text,true))=36,'member B');
select lives_ok($$select public.set_group_rate(current_setting('crm_test.s07a_group')::uuid,current_setting('crm_test.s07a_today')::date,'EUR',900,'{"1":1200}')$$,'group rate');
select ok(length(set_config('crm_test.s07a_lesson',public.create_group_lesson(current_setting('crm_test.s07a_group')::uuid,current_setting('crm_test.s07a_monday')::date,'10:00',null)::text,true))=36,'future group lesson');
select lives_ok($$select public.set_group_membership(current_setting('crm_test.s07a_group')::uuid,'70710000-0000-4000-8000-000000000003',current_setting('crm_test.s07a_today')::date+7,false)$$,'schedule member end');
select is((select attendance_status from public.lesson_participants where lesson_id=current_setting('crm_test.s07a_lesson')::uuid and student_id='70710000-0000-4000-8000-000000000003'),'withdrawn','future attendance withdrawn');
select is(public.correct_group_membership_end(current_setting('crm_test.s07a_member')::uuid,current_setting('crm_test.s07a_today')::date+7,current_setting('crm_test.s07a_monday')::date+2),current_setting('crm_test.s07a_member')::uuid,'extend existing membership id');
select is((select effective_to from public.group_memberships where id=current_setting('crm_test.s07a_member')::uuid),current_setting('crm_test.s07a_monday')::date+2,'new end date');
select is(public.correct_group_membership_end(current_setting('crm_test.s07a_member')::uuid,current_setting('crm_test.s07a_monday')::date+2,current_setting('crm_test.s07a_monday')::date+2),current_setting('crm_test.s07a_member')::uuid,'same date is idempotent');
select is((select attendance_status from public.lesson_participants where lesson_id=current_setting('crm_test.s07a_lesson')::uuid and student_id='70710000-0000-4000-8000-000000000003'),'expected','future roster restored');
select throws_ok($$select public.correct_group_membership_end(current_setting('crm_test.s07a_member')::uuid,current_setting('crm_test.s07a_today')::date+7,null)$$,'P0001','GROUP_MEMBERSHIP_END_STALE','stale expected date rejected');
select is(public.correct_group_membership_end(current_setting('crm_test.s07a_member')::uuid,current_setting('crm_test.s07a_monday')::date+2,null),current_setting('crm_test.s07a_member')::uuid,'cancel future end without new membership');
select ok((select effective_to is null from public.group_memberships where id=current_setting('crm_test.s07a_member')::uuid),'membership open again');
select is((select membership_id from public.lesson_participants where lesson_id=current_setting('crm_test.s07a_lesson')::uuid and student_id='70710000-0000-4000-8000-000000000003'),current_setting('crm_test.s07a_member')::uuid,'same participant membership relation');
reset role;
select is((select count(*)::integer from public.student_lesson_reservations where lesson_id=current_setting('crm_test.s07a_lesson')::uuid),2,'reservations restored');
select is((select count(*)::integer from public.notifications where title_key in ('notifications.group.membershipEndChanged.title','notifications.group.membershipEndCancelled.title') and user_id='70710000-0000-4000-8000-000000000003'),2,'only successful changes produce correction notifications');
set local role authenticated;

select lives_ok($$select public.set_group_membership(current_setting('crm_test.s07a_group')::uuid,'70710000-0000-4000-8000-000000000003',current_setting('crm_test.s07a_today')::date+7,false)$$,'schedule end again');
select lives_ok($$select public.set_group_membership(current_setting('crm_test.s07a_group')::uuid,'70710000-0000-4000-8000-000000000003',current_setting('crm_test.s07a_today')::date+14,true)$$,'schedule separate rejoin');
select throws_ok($$select public.correct_group_membership_end(current_setting('crm_test.s07a_member')::uuid,current_setting('crm_test.s07a_today')::date+7,current_setting('crm_test.s07a_today')::date+21)$$,'P0001','GROUP_MEMBERSHIP_OVERLAP','overlapping rejoin rejected');
select is((select effective_to from public.group_memberships where id=current_setting('crm_test.s07a_member')::uuid),current_setting('crm_test.s07a_today')::date+7,'failed extension leaves end unchanged');
select lives_ok($$select public.set_group_membership(current_setting('crm_test.s07a_group')::uuid,'70710000-0000-4000-8000-000000000004',current_setting('crm_test.s07a_today')::date,false)$$,'end other member today');
select throws_ok($$select public.correct_group_membership_end(current_setting('crm_test.s07a_member_b')::uuid,current_setting('crm_test.s07a_today')::date,null)$$,'P0001','GROUP_MEMBERSHIP_END_NOT_EDITABLE','effective end cannot be rewritten');
select set_config('request.jwt.claim.sub','70710000-0000-4000-8000-000000000002',true);
select throws_ok($$select public.correct_group_membership_end(current_setting('crm_test.s07a_member')::uuid,current_setting('crm_test.s07a_today')::date+7,null)$$,'P0001','GROUP_MEMBERSHIP_NOT_FOUND','other teacher cannot correct membership');
select set_config('request.jwt.claim.sub','70710000-0000-4000-8000-000000000003',true);
select throws_ok($$select public.correct_group_membership_end(current_setting('crm_test.s07a_member')::uuid,current_setting('crm_test.s07a_today')::date+7,null)$$,'P0001','TEACHER_REQUIRED','student cannot correct membership');

reset role;
select * from finish();
rollback;
