begin;

-- Internal helpers; authenticated callers use explicit tenant-scoped RPCs.
create or replace function public.group_teacher_lock(p_teacher_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if p_teacher_id is null then raise exception 'AUTH_REQUIRED'; end if;
 perform pg_catalog.pg_advisory_xact_lock(pg_catalog.hashtextextended(p_teacher_id::text,0));
end $$;
create or replace function public.group_assert_teacher()
returns uuid language plpgsql security definer set search_path='' as $$
declare v_teacher uuid:=auth.uid();
begin
 if v_teacher is null or not public.is_teacher() or not exists(
  select 1 from public.profiles p where p.id=v_teacher and p.is_active) then
   raise exception 'TEACHER_REQUIRED';
 end if;
 perform public.group_teacher_lock(v_teacher);
 return v_teacher;
end $$;
create or replace function public.group_require_owned(p_group_id uuid,p_teacher_id uuid,p_active boolean default true)
returns public.lesson_groups language plpgsql security definer set search_path='' as $$
declare v public.lesson_groups%rowtype;
begin
 select * into v from public.lesson_groups g where g.id=p_group_id and g.teacher_id=p_teacher_id for update;
 if not found then raise exception 'GROUP_NOT_FOUND'; end if;
 if p_active and v.is_archived then raise exception 'GROUP_ARCHIVED'; end if;
 return v;
end $$;
create or replace function public.group_require_lesson(p_lesson_id uuid,p_teacher_id uuid)
returns public.lessons language plpgsql security definer set search_path='' as $$
declare v public.lessons%rowtype;
begin
 select * into v from public.lessons l where l.id=p_lesson_id and l.teacher_id=p_teacher_id and l.lesson_kind='group' for update;
 if not found then raise exception 'GROUP_LESSON_NOT_FOUND'; end if;
 return v;
end $$;

-- An event key is per recipient/occurrence/revision or explicit membership change.
create unique index notifications_group_event_dedup_idx on public.notifications(user_id,(data->>'groupEventKey'))
 where type='group_lesson_event';
create or replace function public.group_notify(
 p_user uuid,p_lesson uuid,p_key text,p_event text,p_data jsonb default '{}'::jsonb)
returns void language plpgsql security definer set search_path='' as $$
begin
 insert into public.notifications(user_id,type,lesson_id,title_key,body_key,data)
 values(p_user,'group_lesson_event',p_lesson,'notifications.group.'||p_event||'.title',
  'notifications.group.'||p_event||'.body',coalesce(p_data,'{}')||jsonb_build_object('groupEventKey',p_key))
 on conflict do nothing;
end $$;

create or replace function public.create_lesson_group(p_name text,p_description text default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_teacher uuid:=public.group_assert_teacher(); v_id uuid;
begin
 insert into public.lesson_groups(teacher_id,name,description)
 values(v_teacher,btrim(p_name),nullif(btrim(p_description),'')) returning id into v_id;
 return v_id;
end $$;
create or replace function public.update_lesson_group(p_group_id uuid,p_name text,p_description text default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_teacher uuid:=public.group_assert_teacher();
begin
 perform public.group_require_owned(p_group_id,v_teacher,false);
 update public.lesson_groups set name=btrim(p_name),description=nullif(btrim(p_description),''),updated_at=now()
 where id=p_group_id;
end $$;

-- Date-specific roster. A pause is not the same as termination of membership.
create or replace function public.group_eligible_members(p_group_id uuid,p_date date)
returns table(membership_id uuid,student_id uuid,attendance_status text)
language sql stable security definer set search_path='' as $$
 select m.id,m.student_id,
  case when r.learning_status='paused' and p_date between r.pause_from and r.pause_until then 'paused' else 'expected' end
 from public.group_memberships m join public.teacher_students r
   on r.teacher_id=m.teacher_id and r.student_id=m.student_id
 join public.profiles p on p.id=m.student_id
 where m.group_id=p_group_id and m.effective_from<=p_date
   and (m.effective_to is null or p_date<m.effective_to)
   and r.is_active and p.is_active and p.role='student' and r.learning_status<>'inactive';
$$;
create or replace function public.group_refresh_roster(p_lesson_id uuid)
returns integer language plpgsql security definer set search_path='' as $$
declare v public.lessons%rowtype; v_date date; v_count integer;
begin
 select * into strict v from public.lessons where id=p_lesson_id and lesson_kind='group' for update;
 if v.status<>'scheduled' or v.starts_at<=now() then return 0; end if;
 v_date:=(v.starts_at at time zone v.group_timezone)::date;
 -- Existing explicit early/late opt-outs are not overwritten. A membership-derived
 -- withdrawal can be restored if a new lesson date is again eligible.
 update public.lesson_participants p set attendance_status='withdrawn',attendance_reason='membership_ended',updated_at=now()
 where p.lesson_id=v.id and p.attendance_status in ('expected','paused')
 and not exists(select 1 from public.group_eligible_members(v.group_id,v_date) m where m.student_id=p.student_id);
 insert into public.lesson_participants(lesson_id,group_id,teacher_id,student_id,membership_id,attendance_status)
 select v.id,v.group_id,v.teacher_id,m.student_id,m.membership_id,m.attendance_status
 from public.group_eligible_members(v.group_id,v_date) m
 on conflict(lesson_id,student_id) do update
 set membership_id=excluded.membership_id,attendance_status=excluded.attendance_status,
 attendance_reason=null,updated_at=now()
 where lesson_participants.attendance_status in ('expected','paused')
    or lesson_participants.attendance_status='withdrawn';
 select count(*)::integer into v_count from public.lesson_participants p
 where p.lesson_id=v.id and p.attendance_status='expected';
 update public.lessons set group_edit_version=group_edit_version+1,updated_at=now() where id=v.id;
 return v_count;
end $$;
create or replace function public.group_refresh_future_rosters(p_group_id uuid)
returns void language plpgsql security definer set search_path='' as $$
declare v_id uuid;
begin
 for v_id in select id from public.lessons where group_id=p_group_id and status='scheduled'
  and starts_at>now() order by starts_at,id loop
   perform public.group_refresh_roster(v_id);
 end loop;
end $$;
create or replace function public.set_group_membership(p_group_id uuid,p_student_id uuid,p_effective_from date,p_join boolean)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_teacher uuid:=public.group_assert_teacher(); v_id uuid;
begin
 perform public.group_require_owned(p_group_id,v_teacher,true);
 if p_effective_from is null or p_effective_from<public.get_teacher_local_date(v_teacher) then
  raise exception 'GROUP_MEMBERSHIP_DATE_IN_PAST';
 end if;
 if p_join is null then raise exception 'GROUP_MEMBERSHIP_ACTION_REQUIRED'; end if;
 if p_join then
   if not exists(select 1 from public.teacher_students r join public.profiles p on p.id=r.student_id
    where r.teacher_id=v_teacher and r.student_id=p_student_id and r.is_active and p.is_active
    and r.learning_status<>'inactive' and p.role='student') then raise exception 'STUDENT_NOT_FOUND'; end if;
   insert into public.group_memberships(group_id,teacher_id,student_id,effective_from)
    values(p_group_id,v_teacher,p_student_id,p_effective_from) returning id into v_id;
 else
   select id into v_id from public.group_memberships where group_id=p_group_id and student_id=p_student_id
    and effective_from<=p_effective_from and (effective_to is null or p_effective_from<effective_to)
    order by effective_from desc limit 1 for update;
   if not found then raise exception 'GROUP_MEMBERSHIP_NOT_FOUND'; end if;
   update public.group_memberships set effective_to=p_effective_from,updated_at=now() where id=v_id;
 end if;
 perform public.group_refresh_future_rosters(p_group_id);
 perform public.group_notify(p_student_id,null,v_id::text||':'||p_effective_from||':'||p_join,'membership',
   jsonb_build_object('groupId',p_group_id,'effectiveFrom',p_effective_from,'joined',p_join));
 return v_id;
end $$;

create or replace function public.group_rate_snapshot(p_group_id uuid,p_date date)
returns table(rate_version_id uuid,currency public.finance_currency,standard_minor bigint,tiers jsonb)
language sql stable security definer set search_path='' as $$
 select r.id,r.currency,r.standard_amount_per_person_minor,
 coalesce((select jsonb_object_agg(t.present_count::text,t.amount_per_person_minor) from public.group_rate_tiers t
  where t.rate_version_id=r.id),'{}'::jsonb)
 from public.group_rate_versions r where r.group_id=p_group_id
 and r.effective_from<=p_date and (r.effective_to is null or p_date<r.effective_to);
$$;
create or replace function public.set_group_rate(
 p_group_id uuid,p_effective_from date,p_currency public.finance_currency,
 p_standard_minor bigint,p_tiers jsonb default '{}'::jsonb)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_teacher uuid:=public.group_assert_teacher(); v_id uuid; v_next date; v_member record;
begin
 perform public.group_require_owned(p_group_id,v_teacher,true);
 if p_effective_from is null or p_effective_from<public.get_teacher_local_date(v_teacher) then
  raise exception 'GROUP_RATE_DATE_IN_PAST';
 end if;
 if p_tiers is null or jsonb_typeof(p_tiers)<>'object' or
 exists(select 1 from jsonb_each(p_tiers) j where j.key !~ '^[1-9][0-9]{0,2}$'
   or jsonb_typeof(j.value)<>'number' or j.value::text !~ '^[1-9][0-9]{0,11}$'
   or (case when j.key ~ '^[1-9][0-9]{0,2}$' then j.key::integer else 501 end)>500) then
  raise exception 'INVALID_GROUP_RATE_TIERS';
 end if;
 -- Close existing effective version, preserving its id and old snapshots.
 select min(effective_from) into v_next from public.group_rate_versions
  where group_id=p_group_id and effective_from>p_effective_from and
  (effective_to is null or effective_to>effective_from);
 update public.group_rate_versions set effective_to=p_effective_from
 where group_id=p_group_id and effective_from<=p_effective_from
 and (effective_to is null or p_effective_from<effective_to);
 insert into public.group_rate_versions(group_id,teacher_id,effective_from,effective_to,currency,standard_amount_per_person_minor)
 values(p_group_id,v_teacher,p_effective_from,v_next,p_currency,p_standard_minor) returning id into v_id;
 insert into public.group_rate_tiers(rate_version_id,present_count,amount_per_person_minor)
 select v_id,j.key::integer,j.value::bigint from jsonb_each_text(p_tiers) j;
 update public.lessons l set group_rate_version_id=v_id,group_currency=p_currency,
   group_standard_amount_minor=p_standard_minor,group_tiers_snapshot=p_tiers,
   group_edit_version=group_edit_version+1,updated_at=now()
 where l.group_id=p_group_id and l.status='scheduled' and l.starts_at>now()
 and l.pricing_date>=p_effective_from and (v_next is null or l.pricing_date<v_next);
 for v_member in select distinct student_id from public.group_memberships m where m.group_id=p_group_id
 and (m.effective_to is null or m.effective_to>p_effective_from)
 and (v_next is null or m.effective_from<v_next) loop
   perform public.group_notify(v_member.student_id,null,v_id::text,'rateChanged',
    jsonb_build_object('groupId',p_group_id,'effectiveFrom',p_effective_from,'currency',p_currency,'standardMinor',p_standard_minor));
 end loop;
 return v_id;
end $$;

create or replace function public.group_valid_slot(p_teacher uuid,p_date date,p_time time,p_duration integer,p_timezone text)
returns timestamptz language plpgsql security definer set search_path='' as $$
declare v_wh public.teacher_working_hours%rowtype;v_interval integer;v_start timestamptz;
begin
 if p_date is null or p_time is null or p_timezone is null or p_duration is null then raise exception 'INVALID_TIME_SLOT'; end if;
 select * into v_wh from public.teacher_working_hours where teacher_id=p_teacher and weekday=extract(isodow from p_date)::integer;
 if not found or not v_wh.is_working then raise exception 'NON_WORKING_DAY'; end if;
 select slot_interval_minutes into strict v_interval from public.teacher_settings where teacher_id=p_teacher;
 if extract(second from p_time)<>0 or mod(extract(epoch from (p_time-v_wh.workday_start))::integer/60,v_interval)<>0 then
   raise exception 'INVALID_TIME_SLOT';
 end if;
 if p_time<v_wh.workday_start or p_date+p_time+make_interval(mins=>p_duration)>p_date+v_wh.workday_end then
  raise exception 'OUTSIDE_WORKING_HOURS';
 end if;
 v_start:=(p_date+p_time) at time zone p_timezone;
 if v_start<=now() then raise exception 'LESSON_IN_PAST'; end if;
 return v_start;
end $$;

create or replace function public.group_insert_occurrence(
 p_group_id uuid,p_teacher uuid,p_date date,p_start timestamptz,p_duration smallint,p_timezone text,
 p_meeting_url text,p_series uuid default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_group public.lesson_groups%rowtype; v_rate record; v_id uuid; v_count integer; v_member record;
begin
 perform public.group_teacher_lock(p_teacher);
 v_group:=public.group_require_owned(p_group_id,p_teacher,true);
 if p_start<=now() then raise exception 'LESSON_IN_PAST'; end if;
 select count(*)::integer into v_count from public.group_eligible_members(p_group_id,p_date) where attendance_status='expected';
 if v_count<(case when v_group.has_scheduled then 1 else 2 end) then raise exception 'GROUP_INSUFFICIENT_MEMBERS'; end if;
 select * into v_rate from public.group_rate_snapshot(p_group_id,p_date);
 if not found then raise exception 'GROUP_RATE_NOT_FOUND'; end if;
 insert into public.lessons(teacher_id,student_id,lesson_kind,group_id,starts_at,ends_at,duration_minutes,
  status,meeting_url,recurring_lesson_id,occurrence_date,pricing_date,group_timezone,group_rate_version_id,
  group_standard_amount_minor,group_currency,group_tiers_snapshot)
 values(p_teacher,null,'group',p_group_id,p_start,p_start+make_interval(mins=>p_duration),p_duration,
  'scheduled',nullif(btrim(p_meeting_url),''),p_series,case when p_series is not null then p_date end,p_date,p_timezone,
  v_rate.rate_version_id,v_rate.standard_minor,v_rate.currency,v_rate.tiers) returning id into v_id;
 perform public.group_refresh_roster(v_id);
 for v_member in select student_id from public.lesson_participants where lesson_id=v_id and attendance_status='expected' loop
   perform public.group_notify(v_member.student_id,v_id,v_id::text||':scheduled','scheduled',
     jsonb_build_object('groupId',p_group_id,'lessonId',v_id,'startsAt',p_start));
 end loop;
 update public.lesson_groups set has_scheduled=true,updated_at=now() where id=p_group_id;
 return v_id;
end $$;
create or replace function public.create_group_lesson(p_group_id uuid,p_lesson_date date,p_start_time time,p_meeting_url text default null)
returns uuid language plpgsql security definer set search_path='' as $$
declare v_teacher uuid:=public.group_assert_teacher(); v_settings public.teacher_settings%rowtype; v_start timestamptz;
begin
 perform public.group_require_owned(p_group_id,v_teacher,true);
 select * into strict v_settings from public.teacher_settings where teacher_id=v_teacher;
 v_start:=public.group_valid_slot(v_teacher,p_lesson_date,p_start_time,v_settings.lesson_duration_minutes,v_settings.schedule_timezone);
 return public.group_insert_occurrence(p_group_id,v_teacher,p_lesson_date,v_start,v_settings.lesson_duration_minutes,
   v_settings.schedule_timezone,p_meeting_url,null);
exception when exclusion_violation then raise exception 'LESSON_TIME_CONFLICT';
end $$;
create or replace function public.move_group_lesson(
 p_lesson_id uuid,p_lesson_date date,p_start_time time,p_meeting_url text default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_teacher uuid:=public.group_assert_teacher(); v_lesson public.lessons%rowtype; v_start timestamptz;
 v_end timestamptz; v_settings public.teacher_settings%rowtype; v_rate record; v_p record;
begin
 v_lesson:=public.group_require_lesson(p_lesson_id,v_teacher);
 perform public.group_require_owned(v_lesson.group_id,v_teacher,true);
 if v_lesson.status<>'scheduled' or v_lesson.starts_at<=now() then raise exception 'GROUP_LESSON_NOT_EDITABLE'; end if;
 select * into strict v_settings from public.teacher_settings where teacher_id=v_teacher;
 v_start:=public.group_valid_slot(v_teacher,p_lesson_date,p_start_time,v_lesson.duration_minutes,v_lesson.group_timezone);
 v_end:=v_start+make_interval(mins=>v_lesson.duration_minutes);
 if v_start<>v_lesson.starts_at and public.is_teacher_recurring_lesson_reserved(v_teacher,v_start,v_end,null)
 and (v_lesson.recurring_lesson_id is null or v_lesson.occurrence_date is distinct from p_lesson_date
 or public.is_teacher_recurring_lesson_reserved(v_teacher,v_start,v_end,v_lesson.recurring_lesson_id)) then
   raise exception 'LESSON_TIME_CONFLICT';
 end if;
 -- Keep original snapshot when chosen; otherwise resolve by target local date.
 if v_start<>v_lesson.starts_at and v_settings.reschedule_price_policy='target_date_tariff' then
   select * into v_rate from public.group_rate_snapshot(v_lesson.group_id,p_lesson_date);
   if not found then raise exception 'GROUP_RATE_NOT_FOUND'; end if;
   update public.lessons set group_rate_version_id=v_rate.rate_version_id,group_currency=v_rate.currency,
     group_standard_amount_minor=v_rate.standard_minor,group_tiers_snapshot=v_rate.tiers,pricing_date=p_lesson_date
     where id=p_lesson_id;
 end if;
 -- Remove current reservations before moving, then refresh roster for new local date.
 delete from public.student_lesson_reservations where lesson_id=p_lesson_id;
 update public.lessons set starts_at=v_start,ends_at=v_end,meeting_url=nullif(btrim(p_meeting_url),''),
   reschedule_price_policy_applied=v_settings.reschedule_price_policy,group_edit_version=group_edit_version+1,updated_at=now()
 where id=p_lesson_id;
 -- The reservation trigger refreshes on date/time change; same-slot edits also rebuild reservations.
 if v_start=v_lesson.starts_at then perform public.group_refresh_roster(p_lesson_id); end if;
 for v_p in select student_id from public.lesson_participants where lesson_id=p_lesson_id and attendance_status<>'withdrawn' loop
  perform public.group_notify(v_p.student_id,p_lesson_id,p_lesson_id::text||':move:'|| (v_lesson.group_edit_version+1)::text,
   'moved',jsonb_build_object('lessonId',p_lesson_id,'startsAt',v_start));
 end loop;
exception when exclusion_violation then raise exception 'LESSON_TIME_CONFLICT';
end $$;

-- Student opts out of OWN participation, never modifies the parent lesson.
create or replace function public.opt_out_group_lesson(p_lesson_id uuid,p_reason text default null)
returns text language plpgsql security definer set search_path='' as $$
declare v_student uuid:=auth.uid(); v_teacher uuid; v_lesson public.lessons%rowtype;
 v_p public.lesson_participants%rowtype; v_hours smallint; v_status text;
begin
 if v_student is null or not exists(select 1 from public.profiles p where p.id=v_student and p.role='student' and p.is_active)
 then raise exception 'STUDENT_REQUIRED'; end if;
 select l.teacher_id into v_teacher from public.lessons l join public.lesson_participants p on p.lesson_id=l.id
 where l.id=p_lesson_id and p.student_id=v_student and l.lesson_kind='group';
 if not found then raise exception 'GROUP_PARTICIPATION_NOT_FOUND'; end if;
 perform public.group_teacher_lock(v_teacher);
 v_lesson:=public.group_require_lesson(p_lesson_id,v_teacher);
 select * into v_p from public.lesson_participants where lesson_id=p_lesson_id and student_id=v_student for update;
 if not found or not exists(select 1 from public.teacher_students r where r.teacher_id=v_teacher and r.student_id=v_student and r.is_active and r.learning_status<>'inactive') then
  raise exception 'GROUP_PARTICIPATION_NOT_FOUND';
 end if;
 if v_p.attendance_status in ('excused_early','excused_late') then return v_p.attendance_status; end if;
 if v_p.attendance_status<>'expected' or v_lesson.status<>'scheduled' or v_lesson.starts_at<=now() then
  raise exception 'GROUP_PARTICIPATION_NOT_EDITABLE';
 end if;
 select free_cancellation_hours into strict v_hours from public.teacher_settings where teacher_id=v_teacher;
 v_status:=case when v_lesson.starts_at-now()>=make_interval(hours=>v_hours) then 'excused_early' else 'excused_late' end;
 update public.lesson_participants set attendance_status=v_status,attendance_reason=nullif(btrim(p_reason),''),
  opted_out_at=now(),opt_out_free_hours=v_hours,opt_out_lesson_starts_at=v_lesson.starts_at,updated_at=now()
 where id=v_p.id;
 update public.lessons set group_edit_version=group_edit_version+1,updated_at=now() where id=p_lesson_id;
 perform public.group_notify(v_teacher,p_lesson_id,v_p.id::text||':opt-out','optOut',jsonb_build_object('lessonId',p_lesson_id,'studentId',v_student,'status',v_status));
 return v_status;
end $$;

-- Scoped, deliberately narrow student read model. No roster, other members'
-- balances, teacher notes or other students' participation metadata.
create or replace function public.list_my_group_lessons(p_from timestamptz,p_until timestamptz)
returns table(lesson_id uuid,group_id uuid,group_name text,starts_at timestamptz,ends_at timestamptz,
 lesson_status public.lesson_status,attendance_status text,meeting_url text,estimated_amount_minor bigint,
 currency public.finance_currency,final_amount_minor bigint)
language plpgsql security definer set search_path='' as $$
declare v_teacher uuid;
begin
 if auth.uid() is null or not exists(select 1 from public.profiles p where p.id=auth.uid() and p.role='student' and p.is_active)
 then raise exception 'STUDENT_REQUIRED'; end if;
 if p_from is null or p_until is null or p_until<=p_from or p_until-p_from>interval '366 days' then raise exception 'INVALID_DATE_RANGE'; end if;
 select teacher_id into v_teacher from public.teacher_students where student_id=auth.uid() and is_active;
 if v_teacher is not null then perform public.reconcile_student_financial_access(v_teacher,auth.uid(),false,null); end if;
 return query select l.id,l.group_id,g.name,l.starts_at,l.ends_at,l.status,p.attendance_status,
  case when l.status='scheduled' and l.starts_at>now()-interval '2 hours' and p.attendance_status='expected'
    and public.is_my_current_student_group_participant(l.id) then l.meeting_url end,
  case when p.attendance_status in ('expected','present') then l.group_standard_amount_minor else 0::bigint end,
  l.group_currency,i.amount_minor
 from public.lesson_participants p join public.lessons l on l.id=p.lesson_id
 join public.lesson_groups g on g.id=l.group_id
 join public.teacher_students r on r.teacher_id=p.teacher_id and r.student_id=p.student_id and r.is_active
 left join public.group_settlement_revisions rev on rev.lesson_id=l.id and rev.revision=l.group_revision
 left join public.group_settlement_items i on i.revision_id=rev.id and i.participant_id=p.id
 where p.student_id=auth.uid() and l.starts_at>=p_from and l.starts_at<p_until
 and (l.starts_at<=now() or p.attendance_status<>'withdrawn') order by l.starts_at,l.id;
end $$;
-- Called only by own scoped DTO. Financial restriction excludes meeting link,
-- not the student's financial records or schedule overview.
create or replace function public.is_my_current_student_group_participant(p_lesson_id uuid)
returns boolean language sql stable security definer set search_path='' as $$
 select exists(select 1 from public.lesson_participants p join public.lessons l on l.id=p.lesson_id
 join public.teacher_students r on r.teacher_id=p.teacher_id and r.student_id=p.student_id
 join public.group_memberships m on m.id=p.membership_id
 left join public.student_financial_access_state f on f.teacher_id=p.teacher_id and f.student_id=p.student_id
 join public.teacher_settings ts on ts.teacher_id=p.teacher_id
 where p.lesson_id=p_lesson_id and p.student_id=auth.uid()
 and r.is_active and r.learning_status<>'inactive'
 and not (r.learning_status='paused' and (l.starts_at at time zone l.group_timezone)::date between r.pause_from and r.pause_until)
 and m.effective_from<=(l.starts_at at time zone l.group_timezone)::date
 and (m.effective_to is null or (l.starts_at at time zone l.group_timezone)::date<m.effective_to)
 and not (ts.financial_blocking_enabled and coalesce(f.is_financially_blocked,false) and not coalesce(f.manual_unlock_active,false)));
$$;

create or replace function public.get_teacher_group_lesson_detail(p_lesson_id uuid)
returns jsonb language plpgsql security definer set search_path='' as $$
declare v_teacher uuid:=public.group_assert_teacher(); v public.lessons%rowtype;
begin
 v:=public.group_require_lesson(p_lesson_id,v_teacher);
 return jsonb_build_object('lesson',to_jsonb(v)-'teacher_note',
  'participants',coalesce((select jsonb_agg(to_jsonb(p) || jsonb_build_object('fullName',u.full_name) order by u.full_name,p.id)
    from public.lesson_participants p join public.profiles u on u.id=p.student_id where p.lesson_id=v.id),'[]'),
  'settlement', (select to_jsonb(r)-'request_payload' from public.group_settlement_revisions r
    where r.lesson_id=v.id and r.revision=v.group_revision),
  'settlementItems',coalesce((select jsonb_agg(to_jsonb(i) order by i.student_id)
    from public.group_settlement_items i join public.group_settlement_revisions r on r.id=i.revision_id
    where r.lesson_id=v.id and r.revision=v.group_revision),'[]'));
end $$;
revoke all on function public.get_teacher_group_lesson_detail(uuid) from public,anon,authenticated;
grant execute on function public.get_teacher_group_lesson_detail(uuid) to authenticated;

-- Explicit grants. Hide internal helper RPCs even where default privileges grant execute.
revoke all on function public.group_teacher_lock(uuid),public.group_assert_teacher(),
 public.group_require_owned(uuid,uuid,boolean),public.group_require_lesson(uuid,uuid),
 public.group_notify(uuid,uuid,text,text,jsonb),public.group_eligible_members(uuid,date),
 public.group_refresh_roster(uuid),public.group_refresh_future_rosters(uuid),public.group_rate_snapshot(uuid,date),
 public.group_valid_slot(uuid,date,time,integer,text),public.group_insert_occurrence(uuid,uuid,date,timestamptz,smallint,text,text,uuid),
 public.is_my_current_student_group_participant(uuid) from public,anon,authenticated;
revoke all on function public.create_lesson_group(text,text),public.update_lesson_group(uuid,text,text),
 public.set_group_membership(uuid,uuid,date,boolean),public.set_group_rate(uuid,date,public.finance_currency,bigint,jsonb),
 public.create_group_lesson(uuid,date,time,text),public.move_group_lesson(uuid,date,time,text),
 public.opt_out_group_lesson(uuid,text),public.list_my_group_lessons(timestamptz,timestamptz) from public,anon,authenticated;
grant execute on function public.create_lesson_group(text,text),public.update_lesson_group(uuid,text,text),
 public.set_group_membership(uuid,uuid,date,boolean),public.set_group_rate(uuid,date,public.finance_currency,bigint,jsonb),
 public.create_group_lesson(uuid,date,time,text),public.move_group_lesson(uuid,date,time,text),
 public.opt_out_group_lesson(uuid,text),public.list_my_group_lessons(timestamptz,timestamptz) to authenticated;
commit;
