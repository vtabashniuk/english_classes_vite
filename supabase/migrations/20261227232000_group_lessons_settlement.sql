begin;
-- D03/D04/D06: one immutable revision for a group outcome, one active charge
-- per participant; amount and currency calculated only on the server.
create or replace function public.group_calculate_settlement(
 p_lesson_id uuid,p_result public.lesson_status,p_attendance jsonb)
returns table(participant_id uuid,student_id uuid,attendance_status text,charge_kind text,
 amount_minor bigint,currency public.finance_currency,reason text)
language plpgsql stable security definer set search_path='' as $$
declare v public.lessons%rowtype; v_n integer; v_unit bigint;
begin
 select * into strict v from public.lessons where id=p_lesson_id and lesson_kind='group';
 if p_result is null or p_result not in ('completed','missed','cancelled') then raise exception 'INVALID_GROUP_OUTCOME'; end if;
 if p_result='cancelled' then
   if p_attendance is distinct from '[]'::jsonb then raise exception 'GROUP_CANCELLATION_NO_CHARGE'; end if;
   return query select p.id,p.student_id,
    case when p.attendance_status='expected' then 'withdrawn' else p.attendance_status end,
    'none'::text,0::bigint,v.group_currency,null::text
   from public.lesson_participants p where p.lesson_id=p_lesson_id order by p.id;
   return;
 end if;
 if v.ends_at>now() then raise exception 'GROUP_LESSON_NOT_ENDED'; end if;
 if p_attendance is null or jsonb_typeof(p_attendance)<>'array' then raise exception 'INVALID_GROUP_ATTENDANCE'; end if;
 if exists(select 1 from jsonb_array_elements(p_attendance) j where jsonb_typeof(j)<>'object'
  or coalesce(j->>'participantId','') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  or coalesce(j->>'status','') not in ('present','absent','excused_early','excused_late','paused','withdrawn')
  or (j ? 'compensationMinor' and (jsonb_typeof(j->'compensationMinor')<>'number' or j->>'compensationMinor' !~ '^[0-9]{1,12}$'))
  or (j ? 'reason' and jsonb_typeof(j->'reason') not in ('string','null'))
  or char_length(coalesce(j->>'reason',''))>500) then raise exception 'INVALID_GROUP_ATTENDANCE'; end if;
 if (select count(*) from jsonb_array_elements(p_attendance))<>(select count(*) from public.lesson_participants p where p.lesson_id=p_lesson_id)
 or exists(select 1 from jsonb_array_elements(p_attendance) j group by (j->>'participantId')::uuid having count(*)<>1)
 or exists(select 1 from jsonb_array_elements(p_attendance) j where not exists(
   select 1 from public.lesson_participants p where p.id=(j->>'participantId')::uuid and p.lesson_id=p_lesson_id))
 then raise exception 'GROUP_ATTENDANCE_INCOMPLETE'; end if;
 -- Excused, paused and withdrawn statuses are not convertible to paid tuition.
 -- Only expected/present/absent may be finalized/corrected to present or absent.
 if exists(select 1 from jsonb_array_elements(p_attendance) j join public.lesson_participants p on p.id=(j->>'participantId')::uuid
  where (p.attendance_status in ('expected','present','absent') and j->>'status' not in ('present','absent'))
   or (p.attendance_status in ('excused_early','excused_late','paused','withdrawn') and p.attendance_status<>j->>'status')) then
   raise exception 'GROUP_ATTENDANCE_STATUS_LOCKED';
 end if;
 if exists(select 1 from jsonb_array_elements(p_attendance) j
  where coalesce((j->>'compensationMinor')::bigint,0)>0 and
   (j->>'status' not in ('absent','excused_late') or nullif(btrim(j->>'reason'),'') is null
    or (j->>'compensationMinor')::bigint>100000000000)) then raise exception 'INVALID_GROUP_COMPENSATION'; end if;
 select count(*)::integer into v_n from jsonb_array_elements(p_attendance) j where j->>'status'='present';
 if (p_result='completed' and v_n=0) or (p_result='missed' and v_n<>0) then raise exception 'GROUP_OUTCOME_ATTENDANCE_MISMATCH'; end if;
 v_unit:=case when v_n=0 then 0 else coalesce((v.group_tiers_snapshot->>v_n::text)::bigint,v.group_standard_amount_minor) end;
 return query select p.id,p.student_id,j->>'status',
   case when j->>'status'='present' then 'tuition'
     when coalesce((j->>'compensationMinor')::bigint,0)>0 then 'absence_compensation' else 'none' end,
   case when j->>'status'='present' then v_unit else coalesce((j->>'compensationMinor')::bigint,0) end,
   v.group_currency,nullif(btrim(j->>'reason'),'')
 from jsonb_array_elements(p_attendance) j join public.lesson_participants p on p.id=(j->>'participantId')::uuid
 order by p.id;
end $$;

create or replace function public.preview_group_settlement(
 p_lesson_id uuid,p_result public.lesson_status,p_attendance jsonb)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_teacher uuid:=public.group_assert_teacher(); v public.lessons%rowtype; v_items jsonb;
begin
 v:=public.group_require_lesson(p_lesson_id,v_teacher);
 select coalesce(jsonb_agg(to_jsonb(i) order by i.participant_id),'[]') into v_items
 from public.group_calculate_settlement(p_lesson_id,p_result,p_attendance) i;
 return jsonb_build_object('lessonId',v.id,'revision',v.group_revision,'editVersion',v.group_edit_version,
   'currency',v.group_currency,'items',v_items,'totalMinor',
   coalesce((select sum((j->>'amount_minor')::bigint) from jsonb_array_elements(v_items) j),0));
end $$;

create or replace function public.finalize_group_settlement(
 p_lesson_id uuid,p_expected_revision integer,p_expected_edit_version bigint,p_request_key uuid,
 p_result public.lesson_status,p_attendance jsonb,p_reason text default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare
 v_teacher uuid:=public.group_assert_teacher(); v public.lessons%rowtype;
 v_revision_id uuid; v_prior public.group_settlement_revisions%rowtype;
 v_old public.group_settlement_items%rowtype; v_item record; v_item_id uuid;
 v_root_id uuid; v_tx_id uuid; v_payload jsonb; v_items jsonb; v_amount bigint; v_n integer;
 v_changed_students uuid[]:='{}'::uuid[]; v_student uuid; v_last uuid;
begin
 v:=public.group_require_lesson(p_lesson_id,v_teacher);
 if p_request_key is null or p_expected_revision is null or p_expected_edit_version is null then raise exception 'GROUP_REQUEST_VERSION_REQUIRED'; end if;
 v_payload:=jsonb_build_object('expectedRevision',p_expected_revision,'expectedEditVersion',p_expected_edit_version,
  'result',p_result,'attendance',p_attendance,'reason',nullif(btrim(p_reason),''));
 select * into v_prior from public.group_settlement_revisions where lesson_id=v.id and request_key=p_request_key;
 if found then
  if v_prior.request_payload is distinct from v_payload then raise exception 'GROUP_IDEMPOTENCY_KEY_REUSED'; end if;
  return v_prior.id;
 end if;
 if p_expected_revision<>v.group_revision or p_expected_edit_version<>v.group_edit_version then raise exception 'GROUP_SETTLEMENT_STALE'; end if;
 if v.status='cancelled' then raise exception 'GROUP_LESSON_CANCELLED'; end if;
 if v.group_revision>0 and nullif(btrim(p_reason),'') is null then raise exception 'GROUP_CORRECTION_REASON_REQUIRED'; end if;
 if p_result='cancelled' and nullif(btrim(p_reason),'') is null then raise exception 'GROUP_CANCELLATION_REASON_REQUIRED'; end if;
 select coalesce(jsonb_agg(to_jsonb(x) order by x.participant_id),'[]') into v_items
 from public.group_calculate_settlement(p_lesson_id,p_result,p_attendance) x;
 select count(*)::integer into v_n from jsonb_array_elements(v_items) j where j->>'attendance_status'='present' and p_result<>'cancelled';
 v_amount:=case when v_n=0 then 0 else coalesce((v.group_tiers_snapshot->>v_n::text)::bigint,v.group_standard_amount_minor) end;
 insert into public.group_settlement_revisions(lesson_id,teacher_id,group_id,revision,request_key,request_payload,
   previous_revision,result_status,present_count,rate_version_id,currency,per_present_minor,reason)
 values(v.id,v_teacher,v.group_id,v.group_revision+1,p_request_key,v_payload,nullif(v.group_revision,0),
  p_result,v_n,v.group_rate_version_id,v.group_currency,v_amount,nullif(btrim(p_reason),''))
 returning id into v_revision_id;
 for v_item in select * from jsonb_to_recordset(v_items) as x(participant_id uuid,student_id uuid,
   attendance_status text,charge_kind text,amount_minor bigint,currency public.finance_currency,reason text)
   order by student_id,participant_id loop
   v_old:=null;
   if v.group_revision>0 then
     select i.* into v_old from public.group_settlement_items i join public.group_settlement_revisions r on r.id=i.revision_id
     where r.lesson_id=v.id and r.revision=v.group_revision and i.participant_id=v_item.participant_id;
     if not found then raise exception 'GROUP_SETTLEMENT_HISTORY_INCOMPLETE'; end if;
   end if;
   v_item_id:=gen_random_uuid();
   v_root_id:=null;
   -- Retain root if monetary amount, currency and charge category unchanged.
   -- Revised attendance/reason still has its own immutable settlement item.
   if v_item.amount_minor>0 and v_old.active_root_id is not null and v_old.amount_minor=v_item.amount_minor
      and v_old.currency=v_item.currency and v_old.charge_kind=v_item.charge_kind then
     v_root_id:=v_old.active_root_id;
   else
     if v_old.active_root_id is not null then
       insert into public.student_finance_transactions(teacher_id,student_id,transaction_type,amount_minor,currency,
         reversal_of_id,metadata,effective_at,created_by)
       values(v_teacher,v_item.student_id,'reversal',v_old.amount_minor,v_old.currency,v_old.active_root_id,
        jsonb_build_object('groupLessonId',v.id,'groupRevision',v.group_revision+1,'reason',p_reason,
          'lessonStartsAt',v.starts_at,'reversedTransactionId',v_old.active_root_id),v.starts_at,v_teacher)
       returning id into v_tx_id;
       v_changed_students:=array_append(v_changed_students,v_item.student_id);
     end if;
     if v_item.amount_minor>0 then v_root_id:=gen_random_uuid(); end if;
   end if;
   insert into public.group_settlement_items(id,revision_id,participant_id,lesson_id,teacher_id,student_id,attendance_status,
    charge_kind,amount_minor,currency,reason,active_root_id)
   values(v_item_id,v_revision_id,v_item.participant_id,v.id,v_teacher,v_item.student_id,v_item.attendance_status,
    v_item.charge_kind,v_item.amount_minor,v_item.currency,v_item.reason,v_root_id);
   if v_root_id is not null and v_root_id is distinct from v_old.active_root_id then
     insert into public.student_finance_transactions(id,teacher_id,student_id,transaction_type,amount_minor,currency,
       lesson_id,group_settlement_item_id,metadata,effective_at,created_by)
     values(v_root_id,v_teacher,v_item.student_id,'lesson_charge',-v_item.amount_minor,v_item.currency,
      v.id,v_item_id,jsonb_build_object('groupId',v.group_id,'groupRevision',v.group_revision+1,'groupChargeKind',v_item.charge_kind,
       'pricingDate',v.pricing_date,'groupRateVersionId',v.group_rate_version_id,'lessonStartsAt',v.starts_at),
      v.starts_at,v_teacher);
     v_changed_students:=array_append(v_changed_students,v_item.student_id);
   end if;
   update public.lesson_participants set attendance_status=v_item.attendance_status,
     attendance_reason=coalesce(v_item.reason,attendance_reason),updated_at=now() where id=v_item.participant_id;
   perform public.group_notify(v_item.student_id,v.id,v_revision_id::text,'settled',
    jsonb_build_object('lessonId',v.id,'attendance',v_item.attendance_status,'amountMinor',v_item.amount_minor,
      'currency',v_item.currency,'revision',v.group_revision+1,'status',p_result));
 end loop;
 update public.lessons set status=p_result,group_revision=group_revision+1,group_edit_version=group_edit_version+1,
  completed_at=case when p_result='completed' then now() end,missed_at=case when p_result='missed' then now() end,
  cancelled_at=case when p_result='cancelled' then now() end,
  cancelled_by=case when p_result='cancelled' then 'teacher'::public.lesson_cancelled_by end,
  cancellation_reason=case when p_result='cancelled' then p_reason end,
  cancellation_charge_mode=case when p_result='cancelled' then 'no_charge'::public.lesson_cancellation_charge_mode end,
  updated_at=now()
 where id=v.id;
 -- This is the final financial event for the participant, not the temporary
 -- balance between a reversal and its replacement.
 for v_student in select distinct u.student_id from unnest(v_changed_students) u(student_id) order by u.student_id loop
   select t.id into v_last from public.student_finance_transactions t where t.teacher_id=v_teacher and t.student_id=v_student
    and (t.metadata->>'groupRevision'=(v.group_revision+1)::text)
    and (t.lesson_id=v.id or t.metadata->>'groupLessonId'=v.id::text)
    order by (t.transaction_type='lesson_charge') desc,t.created_at desc,t.id desc limit 1;
   -- Historical attendance may be settled after the relationship was closed.
   -- Keep the ledger; only currently active access subjects have a policy state.
   if exists(select 1 from public.teacher_students r where r.teacher_id=v_teacher
      and r.student_id=v_student and r.is_active) then
     perform public.reconcile_student_financial_access(v_teacher,v_student,true,v_last);
   end if;
 end loop;
 update public.notifications set is_read=true where user_id=v_teacher and lesson_id=v.id
  and type='group_lesson_event' and data->>'groupEventKey'=v.id::text||':outcomeRequired';
 return v_revision_id;
end $$;

-- Skip intermediate group accounting events in existing after-insert trigger;
-- group finalize reconciles all changed students after the final net state.
create or replace function public.reconcile_student_financial_access_after_transaction()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.group_settlement_item_id is not null or (new.transaction_type='reversal' and exists(
   select 1 from public.student_finance_transactions t where t.id=new.reversal_of_id and t.group_settlement_item_id is not null))
 then return new; end if;
 perform public.reconcile_student_financial_access(new.teacher_id,new.student_id,true,new.id);
 return new;
end $$;

create or replace function public.cancel_group_lesson(p_lesson_id uuid,p_request_key uuid,p_reason text)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_teacher uuid:=public.group_assert_teacher(); v public.lessons%rowtype; v_existing public.group_settlement_revisions%rowtype;
begin
 v:=public.group_require_lesson(p_lesson_id,v_teacher);
 select * into v_existing from public.group_settlement_revisions where lesson_id=v.id and request_key=p_request_key;
 if found then
   if v_existing.result_status<>'cancelled' or v_existing.reason is distinct from nullif(btrim(p_reason),'') then
    raise exception 'GROUP_IDEMPOTENCY_KEY_REUSED';
   end if;
   return v_existing.id;
 end if;
 if v.group_revision<>0 or v.status<>'scheduled' then raise exception 'GROUP_CORRECTION_REQUIRED'; end if;
 return public.finalize_group_settlement(v.id,v.group_revision,v.group_edit_version,p_request_key,'cancelled','[]',p_reason);
end $$;
create or replace function public.set_lesson_group_archived(p_group_id uuid,p_archived boolean)
returns void language plpgsql security definer set search_path='' as $$
declare v_teacher uuid:=public.group_assert_teacher(); v_group public.lesson_groups%rowtype; v_id uuid;
begin
 v_group:=public.group_require_owned(p_group_id,v_teacher,false);
 if p_archived is null then raise exception 'GROUP_ARCHIVE_ACTION_REQUIRED'; end if;
 if p_archived=v_group.is_archived then return; end if;
 if p_archived then
  if exists(select 1 from public.lessons where group_id=p_group_id and status='scheduled' and starts_at<=now()) then
    raise exception 'GROUP_UNFINALIZED_LESSONS';
  end if;
  update public.recurring_lessons set is_active=false,updated_at=now() where group_id=p_group_id and is_active;
  for v_id in select id from public.lessons where group_id=p_group_id and status='scheduled' and starts_at>now() order by starts_at,id loop
   perform public.cancel_group_lesson(v_id,gen_random_uuid(),'group_archived');
  end loop;
 end if;
 update public.lesson_groups set is_archived=p_archived,updated_at=now() where id=p_group_id;
end $$;

-- Read history columns appended to avoid replacing existing view shape.
-- Group reversals carry the same business time as group tuition.
create or replace view public.student_finance_transaction_history with(security_invoker=true) as
select t.id,t.teacher_id,t.student_id,t.transaction_type,t.amount_minor,t.currency,t.lesson_id,t.payment_id,
 t.reversal_of_id,t.description,
 case when t.transaction_type='lesson_charge' then coalesce(nullif(t.metadata->>'lessonStartsAt','')::timestamptz,t.effective_at)
 else t.effective_at end as effective_at,t.created_at,
 (case when t.transaction_type='lesson_charge' then coalesce(nullif(t.metadata->>'lessonStartsAt','')::timestamptz,t.effective_at)
 else t.effective_at end at time zone coalesce(ts.schedule_timezone,'Europe/Kyiv'))::date as effective_date,
 t.metadata,
 case when t.transaction_type='lesson_charge' then coalesce(nullif(t.metadata->>'lessonStartsAt','')::timestamptz,t.effective_at,t.created_at)
 when t.transaction_type='reversal' and t.metadata ? 'groupLessonId' then t.effective_at else t.created_at end as display_at,
 (case when t.transaction_type='lesson_charge' then coalesce(nullif(t.metadata->>'lessonStartsAt','')::timestamptz,t.effective_at,t.created_at)
 when t.transaction_type='reversal' and t.metadata ? 'groupLessonId' then t.effective_at else t.created_at end
 at time zone coalesce(ts.schedule_timezone,'Europe/Kyiv'))::date as display_date,t.group_settlement_item_id
from public.student_finance_transactions t left join public.teacher_settings ts on ts.teacher_id=t.teacher_id;

revoke all on function public.group_calculate_settlement(uuid,public.lesson_status,jsonb) from public,anon,authenticated;
revoke all on function public.preview_group_settlement(uuid,public.lesson_status,jsonb),
 public.finalize_group_settlement(uuid,integer,bigint,uuid,public.lesson_status,jsonb,text),
 public.cancel_group_lesson(uuid,uuid,text),public.set_lesson_group_archived(uuid,boolean) from public,anon,authenticated;
grant execute on function public.preview_group_settlement(uuid,public.lesson_status,jsonb),
 public.finalize_group_settlement(uuid,integer,bigint,uuid,public.lesson_status,jsonb,text),
 public.cancel_group_lesson(uuid,uuid,text),public.set_lesson_group_archived(uuid,boolean) to authenticated;
commit;
