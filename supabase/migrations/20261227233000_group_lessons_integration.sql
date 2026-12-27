-- Reuse the existing recurring engine and individual RPC signatures.
begin;
-- Legacy lesson-specific mutations must never accidentally mutate a whole group.
-- Ownership-filtered guard does not disclose foreign group IDs.
create or replace function public.assert_legacy_individual_lesson(p_lesson_id uuid)
returns void language plpgsql security definer set search_path='' as $$
begin
 if exists(select 1 from public.lessons l where l.id=p_lesson_id and l.lesson_kind='group'
 and (l.teacher_id=auth.uid() or exists(select 1 from public.lesson_participants p where p.lesson_id=l.id and p.student_id=auth.uid())))
 then raise exception 'GROUP_LESSON_REQUIRES_GROUP_RPC'; end if;
end $$;
revoke all on function public.assert_legacy_individual_lesson(uuid) from public,anon,authenticated;


create or replace function public.cancel_lesson(
  p_lesson_id uuid,
  p_reason text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_teacher_id uuid;
  v_lesson public.lessons%rowtype;
  v_pending_request_id uuid;
begin
  perform public.assert_legacy_individual_lesson(p_lesson_id);
  v_teacher_id := auth.uid();

  if v_teacher_id is null then
    raise exception 'AUTH_REQUIRED';
  end if;

  if not public.is_teacher() then
    raise exception 'STUDENT_CANCELLATION_REQUIRES_REQUEST';
  end if;

  select l.*
  into v_lesson
  from public.lessons l
  where l.id = p_lesson_id
    and l.teacher_id = v_teacher_id
  for update;

  if not found then
    raise exception 'LESSON_NOT_FOUND';
  end if;

  if v_lesson.status = 'cancelled'::public.lesson_status then
    raise exception 'LESSON_ALREADY_CANCELLED';
  end if;

  if v_lesson.status = 'completed'::public.lesson_status then
    raise exception 'COMPLETED_LESSON_CANNOT_BE_CANCELLED';
  end if;

  if v_lesson.starts_at <= now() then
    raise exception 'PAST_LESSON_CANNOT_BE_CANCELLED';
  end if;

  select r.id
  into v_pending_request_id
  from public.lesson_cancellation_requests r
  where r.lesson_id = p_lesson_id
    and r.status = 'pending'::public.lesson_cancellation_request_status
  limit 1;

  update public.lessons
  set
    status = 'cancelled',
    cancelled_by = 'teacher',
    cancelled_at = now(),
    cancellation_reason = nullif(btrim(p_reason), ''),
    cancellation_request_id = v_pending_request_id,
    cancellation_charge_mode = 'no_charge'::public.lesson_cancellation_charge_mode,
    cancellation_waiver_reason = null,
    updated_at = now()
  where id = p_lesson_id;

  -- Any pending student request for the lesson is considered resolved by the
  -- teacher's own cancellation. There is still no student charge.
  update public.lesson_cancellation_requests
  set
    status = 'approved',
    resolved_at = now(),
    resolved_by = v_teacher_id,
    charge_mode = 'no_charge'::public.lesson_cancellation_charge_mode,
    updated_at = now()
  where lesson_id = p_lesson_id
    and status = 'pending'::public.lesson_cancellation_request_status;

  perform public.set_lesson_finance_charge_state(
    p_lesson_id,
    false,
    'teacher_cancellation',
    now()
  );

  insert into public.notifications (
    user_id,
    type,
    lesson_id,
    title_key,
    body_key,
    data
  )
  values (
    v_lesson.student_id,
    'lesson_cancelled',
    p_lesson_id,
    'notifications.lessonCancelled.title',
    'notifications.lessonCancelled.byTeacher',
    jsonb_build_object(
      'lessonId', p_lesson_id,
      'startsAt', v_lesson.starts_at,
      'cancelledBy', 'teacher',
      'chargeMode', 'no_charge'
    )
  );
end;
$function$;

create or replace function public.cancel_recurring_series_from_lesson(
  p_lesson_id uuid
)
returns integer
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_teacher_id uuid;
  v_student_id uuid;
  v_recurring_lesson_id uuid;
  v_starts_at timestamptz;
  v_duration_minutes smallint;
  v_status public.lesson_status;
  v_timezone text;
  v_anchor_date date;
  v_selected_local_date date;
  v_cutoff_date date;
  v_cancelled_count integer := 0;
begin
  perform public.assert_legacy_individual_lesson(p_lesson_id);
  v_teacher_id := auth.uid();

  if v_teacher_id is null then
    raise exception 'AUTH_REQUIRED';
  end if;

  if not public.is_teacher() then
    raise exception 'TEACHER_REQUIRED';
  end if;

  select
    l.student_id,
    l.recurring_lesson_id,
    l.starts_at,
    l.duration_minutes,
    l.status
  into
    v_student_id,
    v_recurring_lesson_id,
    v_starts_at,
    v_duration_minutes,
    v_status
  from public.lessons l
  where l.id = p_lesson_id
    and l.teacher_id = v_teacher_id
  for update;

  if not found then
    raise exception 'LESSON_NOT_FOUND';
  end if;

  if v_recurring_lesson_id is null then
    raise exception 'NOT_RECURRING_LESSON';
  end if;

  if v_status <> 'scheduled'::public.lesson_status then
    raise exception 'LESSON_NOT_SCHEDULED';
  end if;

  if v_starts_at <= now() then
    raise exception 'PAST_LESSON_CANNOT_BE_CANCELLED';
  end if;

  select r.timezone, r.anchor_date
  into v_timezone, v_anchor_date
  from public.recurring_lessons r
  where r.id = v_recurring_lesson_id
    and r.teacher_id = v_teacher_id
  for update;

  if not found then
    raise exception 'RECURRING_LESSON_NOT_FOUND';
  end if;

  v_selected_local_date := (v_starts_at at time zone v_timezone)::date;
  v_cutoff_date := v_selected_local_date - 1;

  if v_selected_local_date <= v_anchor_date then
    update public.recurring_lessons
    set is_active = false,
        updated_at = now()
    where id = v_recurring_lesson_id;
  else
    update public.recurring_lessons
    set valid_until = case
          when valid_until is null then v_cutoff_date
          else least(valid_until, v_cutoff_date)
        end,
        updated_at = now()
    where id = v_recurring_lesson_id;
  end if;

  update public.lessons
  set
    status = 'cancelled',
    cancelled_by = 'teacher',
    cancelled_at = now(),
    cancellation_reason = null,
    cancellation_charge_mode = 'no_charge'::public.lesson_cancellation_charge_mode,
    cancellation_waiver_reason = null,
    updated_at = now()
  where recurring_lesson_id = v_recurring_lesson_id
    and starts_at >= v_starts_at
    and status = 'scheduled';

  get diagnostics v_cancelled_count = row_count;

  update public.lesson_cancellation_requests r
  set
    status = 'approved',
    resolved_at = now(),
    resolved_by = v_teacher_id,
    charge_mode = 'no_charge'::public.lesson_cancellation_charge_mode,
    updated_at = now()
  where r.status = 'pending'::public.lesson_cancellation_request_status
    and exists (
      select 1
      from public.lessons l
      where l.id = r.lesson_id
        and l.recurring_lesson_id = v_recurring_lesson_id
        and l.starts_at >= v_starts_at
        and l.status = 'cancelled'::public.lesson_status
        and l.cancelled_by = 'teacher'::public.lesson_cancelled_by
    );

  insert into public.notifications (
    user_id,
    type,
    lesson_id,
    title_key,
    body_key,
    data
  )
  values (
    v_student_id,
    'lesson_cancelled',
    p_lesson_id,
    'notifications.recurringSeriesCancelled.title',
    'notifications.recurringSeriesCancelled.body',
    jsonb_build_object(
      'lessonId', p_lesson_id,
      'startsAt', v_starts_at,
      'durationMinutes', v_duration_minutes,
      'recurringLessonId', v_recurring_lesson_id,
      'cancelledCount', v_cancelled_count,
      'chargeMode', 'no_charge'
    )
  );

  return v_cancelled_count;
end;
$function$;

CREATE OR REPLACE FUNCTION public.complete_lesson (
  p_lesson_id uuid
)
  RETURNS void
  LANGUAGE plpgsql
  SECURITY DEFINER
  SET search_path TO ''
  AS $function$
declare
  v_teacher_id uuid;
  v_status public.lesson_status;
  v_starts_at timestamptz;
begin
  perform public.assert_legacy_individual_lesson(p_lesson_id);
  v_teacher_id := auth.uid();

  if v_teacher_id is null then
    raise exception 'AUTH_REQUIRED';
  end if;

  if not public.is_teacher() then
    raise exception 'TEACHER_REQUIRED';
  end if;

  select
    l.status,
    l.starts_at
  into
    v_status,
    v_starts_at
  from public.lessons l
  where l.id = p_lesson_id
    and l.teacher_id = v_teacher_id
  for update;

  if not found then
    raise exception 'LESSON_NOT_FOUND';
  end if;

  if v_status = 'cancelled' then
    raise exception 'LESSON_CANCELLED';
  end if;

  if v_status = 'completed' then
    raise exception 'LESSON_ALREADY_COMPLETED';
  end if;

  if v_starts_at > now() then
    raise exception 'LESSON_NOT_STARTED';
  end if;

  update public.lessons
  set
    status = 'completed',
    completed_at = now(),
    updated_at = now()
  where id = p_lesson_id;
end;
$function$;

create or replace function public.edit_recurring_series_from_lesson(
  p_lesson_id uuid,
  p_weekday smallint,
  p_start_time time without time zone,
  p_interval_weeks smallint,
  p_valid_until date default null,
  p_meeting_url text default null,
  p_generate_weeks smallint default 8
)
returns table (
  new_recurring_lesson_id uuid,
  created_count integer,
  conflict_count integer,
  cancelled_count integer
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_teacher_id uuid := auth.uid();
  v_student_id uuid;
  v_old_recurring_lesson_id uuid;
  v_starts_at timestamptz;
  v_duration_minutes smallint;
  v_status public.lesson_status;
  v_timezone text;
  v_anchor_date date;
  v_selected_local_date date;
  v_cutoff_date date;
  v_allow_open boolean;
  v_create_result record;
begin
  perform public.assert_legacy_individual_lesson(p_lesson_id);
  if v_teacher_id is null then raise exception 'AUTH_REQUIRED'; end if;
  if not public.is_teacher() then raise exception 'TEACHER_REQUIRED'; end if;

  select
    l.student_id,
    l.recurring_lesson_id,
    l.starts_at,
    l.duration_minutes,
    l.status
  into
    v_student_id,
    v_old_recurring_lesson_id,
    v_starts_at,
    v_duration_minutes,
    v_status
  from public.lessons l
  where l.id = p_lesson_id
    and l.teacher_id = v_teacher_id
  for update;

  if not found then raise exception 'LESSON_NOT_FOUND'; end if;
  if v_old_recurring_lesson_id is null then raise exception 'NOT_RECURRING_LESSON'; end if;
  if v_status <> 'scheduled'::public.lesson_status then raise exception 'LESSON_NOT_SCHEDULED'; end if;
  if v_starts_at <= now() then raise exception 'PAST_LESSON_CANNOT_BE_EDITED'; end if;

  select r.timezone, r.anchor_date
  into v_timezone, v_anchor_date
  from public.recurring_lessons r
  where r.id = v_old_recurring_lesson_id
    and r.teacher_id = v_teacher_id
  for update;

  if not found then raise exception 'RECURRING_LESSON_NOT_FOUND'; end if;

  select ts.allow_open_ended_recurring_lessons
  into v_allow_open
  from public.teacher_settings ts
  where ts.teacher_id = v_teacher_id;

  if p_valid_until is null and not coalesce(v_allow_open, true) then
    raise exception 'END_DATE_REQUIRED';
  end if;

  v_selected_local_date := coalesce(
    (select l.occurrence_date from public.lessons l where l.id = p_lesson_id),
    (v_starts_at at time zone v_timezone)::date
  );
  v_cutoff_date := v_selected_local_date - 1;

  if p_valid_until is not null and p_valid_until < v_selected_local_date then
    raise exception 'INVALID_DATE_RANGE';
  end if;

  if v_selected_local_date <= v_anchor_date then
    update public.recurring_lessons
    set is_active = false, updated_at = now()
    where id = v_old_recurring_lesson_id;
  else
    update public.recurring_lessons
    set
      valid_until = case
        when valid_until is null then v_cutoff_date
        else least(valid_until, v_cutoff_date)
      end,
      updated_at = now()
    where id = v_old_recurring_lesson_id;
  end if;

  update public.lessons
  set
    status = 'cancelled',
    cancelled_by = 'teacher',
    cancelled_at = now(),
    cancellation_reason = null,
    updated_at = now()
  where recurring_lesson_id = v_old_recurring_lesson_id
    and occurrence_date >= v_selected_local_date
    and status = 'scheduled'::public.lesson_status;

  get diagnostics cancelled_count = row_count;

  select * into v_create_result
  from public.create_recurring_lesson_with_generation(
    p_student_id => v_student_id,
    p_weekday => p_weekday,
    p_start_time => p_start_time,
    p_valid_from => v_selected_local_date,
    p_valid_until => p_valid_until,
    p_meeting_url => nullif(trim(p_meeting_url), ''),
    p_interval_weeks => p_interval_weeks,
    p_generate_weeks => p_generate_weeks
  );

  new_recurring_lesson_id := v_create_result.recurring_lesson_id;
  created_count := coalesce(v_create_result.created_count, 0);
  conflict_count := coalesce(v_create_result.conflict_count, 0);

  insert into public.notifications (
    user_id, type, lesson_id, title_key, body_key, data
  ) values (
    v_student_id,
    'recurring_series_changed',
    p_lesson_id,
    'notifications.recurringSeriesChanged.title',
    'notifications.recurringSeriesChanged.body',
    jsonb_build_object(
      'lessonId', p_lesson_id,
      'startsAt', v_starts_at,
      'durationMinutes', v_duration_minutes,
      'oldRecurringLessonId', v_old_recurring_lesson_id,
      'newRecurringLessonId', new_recurring_lesson_id
    )
  );

  return next;
end;
$function$;

create or replace function public.set_lesson_outcome(
  p_lesson_id uuid,
  p_status public.lesson_status
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_teacher_id uuid;
  v_student_id uuid;
  v_current_status public.lesson_status;
  v_starts_at timestamptz;
  v_duration_minutes smallint;
  v_should_notify boolean := false;
  v_title_key text;
  v_body_key text;
begin
  perform public.assert_legacy_individual_lesson(p_lesson_id);
  v_teacher_id := auth.uid();

  if v_teacher_id is null then
    raise exception 'AUTH_REQUIRED';
  end if;

  if not public.is_teacher() then
    raise exception 'TEACHER_REQUIRED';
  end if;

  if p_status not in (
    'completed'::public.lesson_status,
    'missed'::public.lesson_status
  ) then
    raise exception 'INVALID_LESSON_OUTCOME';
  end if;

  select
    l.student_id,
    l.status,
    l.starts_at,
    l.duration_minutes
  into
    v_student_id,
    v_current_status,
    v_starts_at,
    v_duration_minutes
  from public.lessons l
  where l.id = p_lesson_id
    and l.teacher_id = v_teacher_id
  for update;

  if not found then
    raise exception 'LESSON_NOT_FOUND';
  end if;

  if v_starts_at > now() then
    raise exception 'LESSON_NOT_STARTED';
  end if;

  -- Close any student cancellation request that reached lesson start before
  -- allowing a lesson outcome. A pending request takes precedence over an
  -- outcome because the student had already requested cancellation in time.
  if v_current_status = 'scheduled'::public.lesson_status then
    perform public.process_started_lesson_cancellation_requests(p_lesson_id);

    select l.status
    into v_current_status
    from public.lessons l
    where l.id = p_lesson_id
      and l.teacher_id = v_teacher_id
    for update;
  end if;

  if v_current_status = 'cancelled'::public.lesson_status then
    raise exception 'LESSON_CANCELLED';
  end if;

  if v_current_status not in (
    'scheduled'::public.lesson_status,
    'completed'::public.lesson_status,
    'missed'::public.lesson_status
  ) then
    raise exception 'INVALID_LESSON_STATUS_TRANSITION';
  end if;

  if v_current_status = p_status then
    return;
  end if;

  if p_status = 'missed'::public.lesson_status then
    v_should_notify := true;
    v_title_key := 'notifications.lessonStatusChanged.missed.title';
    v_body_key := 'notifications.lessonStatusChanged.missed.body';
  elsif p_status = 'completed'::public.lesson_status
        and v_current_status = 'missed'::public.lesson_status then
    v_should_notify := true;
    v_title_key := 'notifications.lessonStatusChanged.completed.title';
    v_body_key := 'notifications.lessonStatusChanged.completed.body';
  end if;

  if p_status = 'completed'::public.lesson_status then
    update public.lessons
    set
      status = 'completed',
      completed_at = now(),
      missed_at = null,
      updated_at = now()
    where id = p_lesson_id;
  else
    update public.lessons
    set
      status = 'missed',
      missed_at = now(),
      completed_at = null,
      updated_at = now()
    where id = p_lesson_id;
  end if;

  -- completed and missed are both 100% charged. The charge-state helper is
  -- idempotent, so missed -> completed does not create another charge.
  perform public.set_lesson_finance_charge_state(
    p_lesson_id,
    true,
    format('lesson_status:%s_to_%s', v_current_status::text, p_status::text),
    v_starts_at
  );

  update public.notifications
  set is_read = true
  where user_id = v_teacher_id
    and lesson_id = p_lesson_id
    and type = 'lesson_outcome_required'::public.notification_type
    and is_read = false;

  if v_should_notify then
    insert into public.notifications (
      user_id,
      type,
      lesson_id,
      title_key,
      body_key,
      data
    )
    values (
      v_student_id,
      'lesson_status_changed'::public.notification_type,
      p_lesson_id,
      v_title_key,
      v_body_key,
      jsonb_build_object(
        'lessonId', p_lesson_id,
        'startsAt', v_starts_at,
        'durationMinutes', v_duration_minutes,
        'oldStatus', v_current_status::text,
        'newStatus', p_status::text
      )
    );
  end if;
end;
$function$;

create or replace function public.request_lesson_cancellation(
  p_lesson_id uuid,
  p_reason text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_student_id uuid;
  v_lesson public.lessons%rowtype;
  v_student_name text;
  v_free_hours smallint := 6;
  v_minutes_before_start integer;
  v_is_late boolean;
  v_request_id uuid;
begin
  perform public.assert_legacy_individual_lesson(p_lesson_id);
  v_student_id := auth.uid();

  if v_student_id is null then
    raise exception 'AUTH_REQUIRED';
  end if;

  if public.is_teacher() then
    raise exception 'STUDENT_REQUIRED';
  end if;

  select l.*
  into v_lesson
  from public.lessons l
  where l.id = p_lesson_id
    and l.student_id = v_student_id
  for update;

  if not found then
    raise exception 'LESSON_NOT_FOUND';
  end if;

  if v_lesson.status = 'cancelled'::public.lesson_status then
    raise exception 'LESSON_ALREADY_CANCELLED';
  end if;

  if v_lesson.status <> 'scheduled'::public.lesson_status then
    raise exception 'LESSON_NOT_SCHEDULED';
  end if;

  if v_lesson.starts_at <= now() then
    raise exception 'PAST_LESSON_CANNOT_BE_CANCELLED';
  end if;

  if exists (
    select 1
    from public.lesson_cancellation_requests r
    where r.lesson_id = p_lesson_id
      and r.status = 'pending'::public.lesson_cancellation_request_status
  ) then
    raise exception 'CANCELLATION_REQUEST_ALREADY_PENDING';
  end if;

  select coalesce(ts.free_cancellation_hours, 6)
  into v_free_hours
  from public.teacher_settings ts
  where ts.teacher_id = v_lesson.teacher_id;

  v_free_hours := coalesce(v_free_hours, 6);
  v_minutes_before_start := greatest(
    floor(extract(epoch from (v_lesson.starts_at - now())) / 60)::integer,
    0
  );
  v_is_late := v_minutes_before_start < (v_free_hours::integer * 60);

  insert into public.lesson_cancellation_requests (
    lesson_id,
    teacher_id,
    student_id,
    reason,
    free_cancellation_hours_snapshot,
    minutes_before_start,
    is_late
  )
  values (
    v_lesson.id,
    v_lesson.teacher_id,
    v_lesson.student_id,
    nullif(btrim(p_reason), ''),
    v_free_hours,
    v_minutes_before_start,
    v_is_late
  )
  returning id into v_request_id;

  select coalesce(nullif(btrim(p.full_name), ''), p.email)
  into v_student_name
  from public.profiles p
  where p.id = v_lesson.student_id;

  insert into public.notifications (
    user_id,
    type,
    lesson_id,
    title_key,
    body_key,
    data
  )
  values (
    v_lesson.teacher_id,
    'lesson_cancellation_requested',
    v_lesson.id,
    'notifications.lessonCancellationRequest.title',
    'notifications.lessonCancellationRequest.body',
    jsonb_build_object(
      'requestId', v_request_id,
      'lessonId', v_lesson.id,
      'studentName', v_student_name,
      'startsAt', v_lesson.starts_at,
      'requestedAt', now(),
      'reason', nullif(btrim(p_reason), ''),
      'freeCancellationHours', v_free_hours,
      'minutesBeforeStart', v_minutes_before_start,
      'isLate', v_is_late,
      'priceAmountMinor', v_lesson.price_amount_minor,
      'priceCurrency', v_lesson.price_currency
    )
  );
end;
$function$;

create or replace function public.preview_lesson_cancellation(
  p_lesson_id uuid
)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_student_id uuid;
  v_lesson public.lessons%rowtype;
  v_free_hours smallint := 6;
  v_minutes_before_start integer;
  v_is_late boolean;
begin
  perform public.assert_legacy_individual_lesson(p_lesson_id);
  v_student_id := auth.uid();

  if v_student_id is null then
    raise exception 'AUTH_REQUIRED';
  end if;

  if public.is_teacher() then
    raise exception 'STUDENT_REQUIRED';
  end if;

  select l.*
  into v_lesson
  from public.lessons l
  where l.id = p_lesson_id
    and l.student_id = v_student_id;

  if not found then
    raise exception 'LESSON_NOT_FOUND';
  end if;

  if v_lesson.status = 'cancelled'::public.lesson_status then
    raise exception 'LESSON_ALREADY_CANCELLED';
  end if;

  if v_lesson.status <> 'scheduled'::public.lesson_status then
    raise exception 'LESSON_NOT_SCHEDULED';
  end if;

  if v_lesson.starts_at <= now() then
    raise exception 'PAST_LESSON_CANNOT_BE_CANCELLED';
  end if;

  if exists (
    select 1
    from public.lesson_cancellation_requests r
    where r.lesson_id = p_lesson_id
      and r.status = 'pending'::public.lesson_cancellation_request_status
  ) then
    raise exception 'CANCELLATION_REQUEST_ALREADY_PENDING';
  end if;

  select coalesce(ts.free_cancellation_hours, 6)
  into v_free_hours
  from public.teacher_settings ts
  where ts.teacher_id = v_lesson.teacher_id;

  v_free_hours := coalesce(v_free_hours, 6);
  v_minutes_before_start := greatest(
    floor(extract(epoch from (v_lesson.starts_at - now())) / 60)::integer,
    0
  );
  v_is_late := v_minutes_before_start < (v_free_hours::integer * 60);

  return jsonb_build_object(
    'lessonId', v_lesson.id,
    'startsAt', v_lesson.starts_at,
    'freeCancellationHours', v_free_hours,
    'minutesBeforeStart', v_minutes_before_start,
    'isLate', v_is_late,
    'priceAmountMinor', v_lesson.price_amount_minor,
    'priceCurrency', v_lesson.price_currency
  );
end;
$function$;

create or replace function public.update_lesson_schedule(
  p_lesson_id uuid,
  p_lesson_date date,
  p_start_time time without time zone,
  p_meeting_url text default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_teacher_id uuid := auth.uid();
  v_lesson public.lessons%rowtype;
  v_updated_lesson public.lessons%rowtype;
  v_timezone text;
  v_workday_start time;
  v_workday_end time;
  v_is_working boolean;
  v_slot_interval integer;
  v_duration integer;
  v_starts_at timestamptz;
  v_ends_at timestamptz;
  v_minutes_from_midnight integer;
  v_workday_start_minutes integer;
  v_target_local_date date;
  v_reserved_any boolean;
  v_reserved_other_series boolean;
begin
  perform public.assert_legacy_individual_lesson(p_lesson_id);
  if v_teacher_id is null then
    raise exception 'AUTH_REQUIRED';
  end if;

  if not public.is_teacher() then
    raise exception 'TEACHER_REQUIRED';
  end if;

  select l.*
  into v_lesson
  from public.lessons l
  where l.id = p_lesson_id
    and l.teacher_id = v_teacher_id
  for update;

  if not found then
    raise exception 'LESSON_NOT_FOUND';
  end if;

  if v_lesson.status <> 'scheduled'::public.lesson_status then
    raise exception 'LESSON_NOT_SCHEDULED';
  end if;

  if v_lesson.starts_at <= now() then
    raise exception 'PAST_LESSON_CANNOT_BE_EDITED';
  end if;

  if exists (
    select 1
    from public.lesson_cancellation_requests r
    where r.lesson_id = p_lesson_id
      and r.status = 'pending'::public.lesson_cancellation_request_status
  ) then
    raise exception 'CANCELLATION_REQUEST_PENDING';
  end if;

  if exists (
    select 1
    from public.lesson_requests r
    where r.request_type = 'reschedule'::public.lesson_request_type
      and r.lesson_id = p_lesson_id
      and r.status = 'pending'::public.lesson_request_status
  ) then
    raise exception 'RESCHEDULE_REQUEST_PENDING';
  end if;

  select
    ts.schedule_timezone,
    ts.slot_interval_minutes
  into
    v_timezone,
    v_slot_interval
  from public.teacher_settings ts
  where ts.teacher_id = v_teacher_id;

  if not found then
    raise exception 'TEACHER_SETTINGS_NOT_FOUND';
  end if;

  select
    wh.is_working,
    wh.workday_start,
    wh.workday_end
  into
    v_is_working,
    v_workday_start,
    v_workday_end
  from public.teacher_working_hours wh
  where wh.teacher_id = v_teacher_id
    and wh.weekday = extract(isodow from p_lesson_date)::integer;

  if not found or not v_is_working then
    raise exception 'NON_WORKING_DAY';
  end if;

  v_duration := v_lesson.duration_minutes;

  v_minutes_from_midnight :=
      extract(hour from p_start_time)::integer * 60
    + extract(minute from p_start_time)::integer;

  v_workday_start_minutes :=
      extract(hour from v_workday_start)::integer * 60
    + extract(minute from v_workday_start)::integer;

  if mod(v_minutes_from_midnight - v_workday_start_minutes, v_slot_interval) <> 0
     or extract(second from p_start_time) <> 0 then
    raise exception 'INVALID_TIME_SLOT';
  end if;

  if p_start_time < v_workday_start
     or p_lesson_date + p_start_time + make_interval(mins => v_duration)
        > p_lesson_date + v_workday_end then
    raise exception 'OUTSIDE_WORKING_HOURS';
  end if;

  v_starts_at := (p_lesson_date::timestamp + p_start_time) at time zone v_timezone;
  v_ends_at := v_starts_at + make_interval(mins => v_duration);

  if v_starts_at <= now() then
    raise exception 'LESSON_IN_PAST';
  end if;

  if v_lesson.starts_at is distinct from v_starts_at then
    if exists (
      select 1
      from public.lessons l
      where l.id <> p_lesson_id
        and l.status <> 'cancelled'::public.lesson_status
        and (l.teacher_id = v_teacher_id or l.student_id = v_lesson.student_id)
        and l.starts_at < v_ends_at
        and l.ends_at > v_starts_at
    ) then
      raise exception 'LESSON_TIME_CONFLICT';
    end if;

    -- Recurring rules reserve their time even beyond the materialized horizon.
    -- A recurring occurrence may move within its own original occurrence date
    -- (the old slot then becomes an explicit exception), but it may not be
    -- moved onto another occurrence of the same series or onto another series.
    v_reserved_any := public.is_teacher_recurring_lesson_reserved(
      v_teacher_id,
      v_starts_at,
      v_ends_at,
      null
    );

    if v_reserved_any then
      if v_lesson.recurring_lesson_id is null then
        raise exception 'LESSON_TIME_CONFLICT';
      end if;

      v_reserved_other_series := public.is_teacher_recurring_lesson_reserved(
        v_teacher_id,
        v_starts_at,
        v_ends_at,
        v_lesson.recurring_lesson_id
      );

      if v_reserved_other_series then
        raise exception 'LESSON_TIME_CONFLICT';
      end if;

      v_target_local_date := (v_starts_at at time zone v_timezone)::date;

      if v_lesson.occurrence_date is null
         or v_target_local_date <> v_lesson.occurrence_date then
        raise exception 'LESSON_TIME_CONFLICT';
      end if;
    end if;
  end if;

  update public.lessons
  set
    starts_at = v_starts_at,
    ends_at = v_ends_at,
    meeting_url = nullif(btrim(p_meeting_url), ''),
    updated_at = now()
  where id = p_lesson_id
  returning * into v_updated_lesson;

  if v_lesson.starts_at is distinct from v_starts_at then
    insert into public.notifications (
      user_id,
      type,
      lesson_id,
      title_key,
      body_key,
      data
    )
    values (
      v_lesson.student_id,
      'lesson_rescheduled'::public.notification_type,
      p_lesson_id,
      'notifications.lessonRescheduled.title',
      'notifications.lessonRescheduled.body',
      jsonb_build_object(
        'lessonId', p_lesson_id,
        'oldStartsAt', v_lesson.starts_at,
        'startsAt', v_starts_at,
        'durationMinutes', v_duration,
        'oldPriceAmountMinor', v_lesson.price_amount_minor,
        'oldPriceCurrency', v_lesson.price_currency,
        'priceAmountMinor', v_updated_lesson.price_amount_minor,
        'priceCurrency', v_updated_lesson.price_currency,
        'reschedulePricePolicyApplied', v_updated_lesson.reschedule_price_policy_applied
      )
    );
  end if;
exception
  when exclusion_violation then
    raise exception 'LESSON_TIME_CONFLICT';
end;
$function$;

create or replace function public.preview_lesson_reschedule(p_lesson_id uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_student_id uuid := auth.uid();
  v_lesson public.lessons%rowtype;
  v_notice_hours smallint := 6;
  v_minutes_before_start integer;
  v_reason text := null;
begin
  perform public.assert_legacy_individual_lesson(p_lesson_id);
  if v_student_id is null then raise exception 'AUTH_REQUIRED'; end if;
  if public.is_teacher() then raise exception 'STUDENT_REQUIRED'; end if;

  select l.* into v_lesson
  from public.lessons l
  where l.id = p_lesson_id
    and l.student_id = v_student_id;

  if not found then raise exception 'LESSON_NOT_FOUND'; end if;

  select coalesce(ts.free_cancellation_hours, 6)
  into v_notice_hours
  from public.teacher_settings ts
  where ts.teacher_id = v_lesson.teacher_id;
  v_notice_hours := coalesce(v_notice_hours, 6);

  v_minutes_before_start := greatest(
    floor(extract(epoch from (v_lesson.starts_at - now())) / 60)::integer,
    0
  );

  if v_lesson.status <> 'scheduled'::public.lesson_status then
    v_reason := 'LESSON_NOT_SCHEDULED';
  elsif v_lesson.starts_at <= now() then
    v_reason := 'LESSON_ALREADY_STARTED';
  elsif v_minutes_before_start < v_notice_hours::integer * 60 then
    v_reason := 'RESCHEDULE_WINDOW_CLOSED';
  elsif exists (
    select 1 from public.lesson_cancellation_requests r
    where r.lesson_id = v_lesson.id
      and r.status = 'pending'::public.lesson_cancellation_request_status
  ) then
    v_reason := 'CANCELLATION_REQUEST_PENDING';
  elsif exists (
    select 1 from public.lesson_requests r
    where r.request_type = 'reschedule'::public.lesson_request_type
      and r.lesson_id = v_lesson.id
      and r.status = 'pending'::public.lesson_request_status
  ) then
    v_reason := 'RESCHEDULE_REQUEST_PENDING';
  end if;

  return jsonb_build_object(
    'canRequest', v_reason is null,
    'reason', v_reason,
    'noticeHours', v_notice_hours,
    'minutesBeforeStart', v_minutes_before_start,
    'startsAt', v_lesson.starts_at,
    'durationMinutes', v_lesson.duration_minutes
  );
end;
$function$;

create or replace function public.get_lesson_reschedule_availability(
  p_lesson_id uuid,
  p_date date
)
returns table (
  starts_at timestamptz,
  ends_at timestamptz,
  schedule_timezone text,
  duration_minutes smallint
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_student_id uuid := auth.uid();
  v_lesson public.lessons%rowtype;
  v_timezone text;
  v_slot_interval smallint;
  v_is_working boolean;
  v_workday_start time;
  v_workday_end time;
  v_local_day_start timestamp;
  v_local_last_start timestamp;
  v_notice_hours smallint := 6;
  v_minutes_before_start integer;
begin
  perform public.assert_legacy_individual_lesson(p_lesson_id);
  if v_student_id is null then raise exception 'AUTH_REQUIRED'; end if;
  if public.is_teacher() then raise exception 'STUDENT_REQUIRED'; end if;

  select l.* into v_lesson
  from public.lessons l
  where l.id = p_lesson_id
    and l.student_id = v_student_id;

  if not found then raise exception 'LESSON_NOT_FOUND'; end if;
  if v_lesson.status <> 'scheduled'::public.lesson_status then
    raise exception 'LESSON_NOT_SCHEDULED';
  end if;
  if v_lesson.starts_at <= now() then raise exception 'LESSON_ALREADY_STARTED'; end if;

  select
    ts.schedule_timezone,
    ts.slot_interval_minutes,
    coalesce(ts.free_cancellation_hours, 6)
  into v_timezone, v_slot_interval, v_notice_hours
  from public.teacher_settings ts
  where ts.teacher_id = v_lesson.teacher_id;

  if not found then raise exception 'TEACHER_SETTINGS_NOT_FOUND'; end if;

  v_minutes_before_start := greatest(
    floor(extract(epoch from (v_lesson.starts_at - now())) / 60)::integer,
    0
  );
  if v_minutes_before_start < v_notice_hours::integer * 60 then
    raise exception 'RESCHEDULE_WINDOW_CLOSED';
  end if;

  if exists (
    select 1 from public.lesson_cancellation_requests r
    where r.lesson_id = v_lesson.id
      and r.status = 'pending'::public.lesson_cancellation_request_status
  ) then
    raise exception 'CANCELLATION_REQUEST_PENDING';
  end if;

  if exists (
    select 1 from public.lesson_requests r
    where r.request_type = 'reschedule'::public.lesson_request_type
      and r.lesson_id = v_lesson.id
      and r.status = 'pending'::public.lesson_request_status
  ) then
    raise exception 'RESCHEDULE_REQUEST_PENDING';
  end if;

  select wh.is_working, wh.workday_start, wh.workday_end
  into v_is_working, v_workday_start, v_workday_end
  from public.teacher_working_hours wh
  where wh.teacher_id = v_lesson.teacher_id
    and wh.weekday = extract(isodow from p_date)::integer;

  if not found or not v_is_working then return; end if;

  v_local_day_start := p_date + v_workday_start;
  v_local_last_start := p_date + v_workday_end
    - make_interval(mins => v_lesson.duration_minutes);
  if v_local_last_start < v_local_day_start then return; end if;

  return query
  select
    slot.slot_local at time zone v_timezone,
    (slot.slot_local at time zone v_timezone)
      + make_interval(mins => v_lesson.duration_minutes),
    v_timezone,
    v_lesson.duration_minutes
  from pg_catalog.generate_series(
    v_local_day_start,
    v_local_last_start,
    make_interval(mins => v_slot_interval)
  ) as slot(slot_local)
  where public.is_lesson_reschedule_target_available(
    v_lesson.id,
    slot.slot_local at time zone v_timezone
  )
  order by 1;
end;
$function$;

create or replace function public.create_lesson_reschedule_request(
  p_lesson_id uuid,
  p_requested_starts_at timestamptz,
  p_message text default null
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
begin
  perform public.assert_legacy_individual_lesson(p_lesson_id);
  perform public.assert_current_student_learning_active();
  perform public.assert_current_student_financial_access();
  return public.create_lesson_reschedule_request_unrestricted(
    p_lesson_id,
    p_requested_starts_at,
    p_message
  );
end;
$function$;

create or replace function public.set_lesson_finance_charge_state(
  p_lesson_id uuid,
  p_should_charge boolean,
  p_reason text default null,
  p_effective_at timestamptz default null
)
returns void
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_lesson public.lessons%rowtype;
  v_root public.student_finance_transactions%rowtype;
  v_head public.student_finance_transactions%rowtype;
  v_head_id uuid;
  v_head_depth integer := 0;
  v_is_charged boolean := false;
begin
  if exists(select 1 from public.lessons where id=p_lesson_id and lesson_kind='group') then
    raise exception 'GROUP_LESSON_REQUIRES_GROUP_RPC';
  end if;
  select l.*
  into v_lesson
  from public.lessons l
  where l.id = p_lesson_id;

  if not found then
    raise exception 'LESSON_NOT_FOUND';
  end if;

  select t.*
  into v_root
  from public.student_finance_transactions t
  where t.lesson_id = p_lesson_id
    and t.transaction_type = 'lesson_charge'::public.finance_transaction_type
  limit 1;

  if not found then
    if not p_should_charge then
      return;
    end if;

    if v_lesson.price_amount_minor is null
       or v_lesson.price_currency is null
       or v_lesson.price_rate_id is null then
      raise exception 'LESSON_PRICE_NOT_SET';
    end if;

    insert into public.student_finance_transactions (
      teacher_id,
      student_id,
      transaction_type,
      amount_minor,
      currency,
      lesson_id,
      description,
      metadata,
      effective_at,
      created_by
    )
    values (
      v_lesson.teacher_id,
      v_lesson.student_id,
      'lesson_charge'::public.finance_transaction_type,
      -v_lesson.price_amount_minor,
      v_lesson.price_currency,
      v_lesson.id,
      null,
      jsonb_build_object(
        'reason', coalesce(p_reason, 'lesson_outcome'),
        'pricingDate', v_lesson.pricing_date,
        'priceRateId', v_lesson.price_rate_id,
        'lessonStartsAt', v_lesson.starts_at
      ),
      v_lesson.starts_at,
      v_lesson.teacher_id
    );

    return;
  end if;

  with recursive charge_chain as (
    select
      t.id,
      t.amount_minor,
      t.currency,
      t.reversal_of_id,
      0::integer as depth
    from public.student_finance_transactions t
    where t.id = v_root.id

    union all

    select
      r.id,
      r.amount_minor,
      r.currency,
      r.reversal_of_id,
      c.depth + 1
    from charge_chain c
    join public.student_finance_transactions r
      on r.reversal_of_id = c.id
     and r.transaction_type = 'reversal'::public.finance_transaction_type
  )
  select c.id, c.depth
  into v_head_id, v_head_depth
  from charge_chain c
  order by c.depth desc
  limit 1;

  select t.*
  into v_head
  from public.student_finance_transactions t
  where t.id = v_head_id;

  v_is_charged := (mod(v_head_depth, 2) = 0);

  if v_is_charged = p_should_charge then
    return;
  end if;

  insert into public.student_finance_transactions (
    teacher_id,
    student_id,
    transaction_type,
    amount_minor,
    currency,
    reversal_of_id,
    description,
    metadata,
    effective_at,
    created_by
  )
  values (
    v_lesson.teacher_id,
    v_lesson.student_id,
    'reversal'::public.finance_transaction_type,
    -v_head.amount_minor,
    v_head.currency,
    v_head.id,
    null,
    jsonb_build_object(
      'reason', coalesce(p_reason, 'lesson_outcome'),
      'lessonId', v_lesson.id,
      'lessonStartsAt', v_lesson.starts_at,
      'reversedTransactionId', v_head.id,
      'targetChargedState', p_should_charge
    ),
    v_lesson.starts_at,
    v_lesson.teacher_id
  );
end;
$function$;

create or replace function public.preserve_lesson_price_on_reschedule()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_timezone text;
  v_policy text;
  v_target_pricing_date date;
  v_rate public.student_lesson_rates%rowtype;
begin
  if new.lesson_kind='group' then return new; end if;
  if new.starts_at is distinct from old.starts_at then
    select
      ts.schedule_timezone,
      ts.reschedule_price_policy
    into
      v_timezone,
      v_policy
    from public.teacher_settings ts
    where ts.teacher_id = new.teacher_id;

    v_policy := coalesce(v_policy, 'keep_original');

    if v_policy = 'target_date_tariff' then
      v_target_pricing_date :=
        (new.starts_at at time zone coalesce(v_timezone, 'Europe/Kyiv'))::date;

      new.pricing_date := v_target_pricing_date;

      select r.*
      into v_rate
      from public.student_lesson_rates r
      where r.teacher_id = new.teacher_id
        and r.student_id = new.student_id
        and r.effective_from <= v_target_pricing_date
        and (r.effective_to is null or v_target_pricing_date < r.effective_to)
      order by r.effective_from desc
      limit 1;

      if found then
        new.price_rate_id := v_rate.id;
        new.price_amount_minor := v_rate.amount_minor;
        new.price_currency := v_rate.currency;
      else
        new.price_rate_id := null;
        new.price_amount_minor := null;
        new.price_currency := null;
      end if;
    else
      new.pricing_date := old.pricing_date;
      new.price_rate_id := old.price_rate_id;
      new.price_amount_minor := old.price_amount_minor;
      new.price_currency := old.price_currency;
    end if;

    new.reschedule_price_policy_applied := v_policy;
  end if;

  return new;
end;
$function$;

create or replace function public.create_recurring_lesson(
  p_student_id uuid,
  p_weekday smallint,
  p_start_time time without time zone,
  p_valid_from date,
  p_valid_until date default null::date,
  p_meeting_url text default null::text,
  p_interval_weeks smallint default 1
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_teacher_id uuid := auth.uid();
  v_timezone text;
  v_workday_start time;
  v_workday_end time;
  v_is_working boolean;
  v_duration smallint;
  v_slot_interval smallint;
  v_local_today date;
  v_anchor_date date;
  v_minutes_from_midnight integer;
  v_workday_start_minutes integer;
  v_end_time time;
  v_recurring_lesson_id uuid;
begin
  if v_teacher_id is null then raise exception 'AUTH_REQUIRED'; end if;
  if not public.is_teacher() then raise exception 'TEACHER_REQUIRED'; end if;
  if not public.is_my_active_student(p_student_id) then raise exception 'STUDENT_NOT_FOUND'; end if;
  perform public.group_teacher_lock(v_teacher_id);

  select ts.schedule_timezone, ts.lesson_duration_minutes, ts.slot_interval_minutes
  into v_timezone, v_duration, v_slot_interval
  from public.teacher_settings ts where ts.teacher_id = v_teacher_id;
  if not found then raise exception 'TEACHER_SETTINGS_NOT_FOUND'; end if;
  if not exists (
    select 1
    from pg_catalog.pg_timezone_names tz
    where tz.name = v_timezone
  ) then
    raise exception 'INVALID_TIMEZONE';
  end if;

  if p_weekday < 1 or p_weekday > 7 then raise exception 'INVALID_WEEKDAY'; end if;

  select wh.is_working, wh.workday_start, wh.workday_end
  into v_is_working, v_workday_start, v_workday_end
  from public.teacher_working_hours wh
  where wh.teacher_id = v_teacher_id and wh.weekday = p_weekday;
  if not found or not v_is_working then raise exception 'NON_WORKING_DAY'; end if;

  if p_interval_weeks < 1 or p_interval_weeks > 52 then raise exception 'INVALID_INTERVAL_WEEKS'; end if;
  if extract(second from p_start_time) <> 0 then raise exception 'INVALID_TIME_SLOT'; end if;

  v_local_today := (now() at time zone v_timezone)::date;
  if p_valid_from < v_local_today then raise exception 'VALID_FROM_IN_PAST'; end if;
  if p_valid_until is not null and p_valid_until < p_valid_from then raise exception 'INVALID_DATE_RANGE'; end if;

  v_anchor_date := p_valid_from
    + ((p_weekday - extract(isodow from p_valid_from)::integer + 7) % 7);
  if p_valid_until is not null and v_anchor_date > p_valid_until then
    raise exception 'NO_OCCURRENCE_IN_DATE_RANGE';
  end if;

  if p_start_time < v_workday_start then raise exception 'OUTSIDE_WORKING_HOURS'; end if;
  v_end_time := p_start_time + make_interval(mins => v_duration);
  if date '2000-01-01' + p_start_time + make_interval(mins => v_duration)
       > date '2000-01-01' + v_workday_end then
    raise exception 'OUTSIDE_WORKING_HOURS';
  end if;

  v_minutes_from_midnight := extract(hour from p_start_time)::integer * 60
    + extract(minute from p_start_time)::integer;
  v_workday_start_minutes := extract(hour from v_workday_start)::integer * 60
    + extract(minute from v_workday_start)::integer;
  if mod(v_minutes_from_midnight - v_workday_start_minutes, v_slot_interval) <> 0 then
    raise exception 'INVALID_TIME_SLOT';
  end if;

  if exists (
    select 1 from public.recurring_lessons r
    where r.teacher_id = v_teacher_id
      and r.is_active = true
      and public.recurring_patterns_overlap(
        p_weekday, v_anchor_date, p_interval_weeks, p_valid_until,
        p_start_time, v_end_time,
        r.weekday, r.anchor_date, r.interval_weeks, r.valid_until,
        r.start_time, r.start_time + make_interval(mins => r.duration_minutes)
      )
  ) then
    raise exception 'RECURRING_TEACHER_CONFLICT';
  end if;

  if exists (
    select 1 from public.teacher_schedule_block_series s
    where s.teacher_id = v_teacher_id
      and s.is_active = true
      and public.recurring_patterns_overlap(
        p_weekday, v_anchor_date, p_interval_weeks, p_valid_until,
        p_start_time, v_end_time,
        s.weekday, s.anchor_date, s.interval_weeks, s.valid_until,
        s.start_time, s.end_time
      )
  ) then
    raise exception 'RECURRING_BLOCK_SERIES_CONFLICT';
  end if;

  insert into public.recurring_lessons (
    student_id, teacher_id, weekday, start_time, timezone,
    duration_minutes, valid_from, valid_until, anchor_date,
    interval_weeks, meeting_url, is_active
  ) values (
    p_student_id, v_teacher_id, p_weekday, p_start_time, v_timezone,
    v_duration, p_valid_from, p_valid_until, v_anchor_date,
    p_interval_weeks, nullif(trim(p_meeting_url), ''), true
  ) returning id into v_recurring_lesson_id;

  return v_recurring_lesson_id;
end;
$function$;

create or replace function public.create_group_recurring_rule(
  p_group_id uuid,
  p_weekday smallint,
  p_start_time time without time zone,
  p_valid_from date,
  p_valid_until date default null::date,
  p_meeting_url text default null::text,
  p_interval_weeks smallint default 1
)
returns uuid
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_teacher_id uuid := public.group_assert_teacher();
  v_timezone text;
  v_workday_start time;
  v_workday_end time;
  v_is_working boolean;
  v_duration smallint;
  v_slot_interval smallint;
  v_local_today date;
  v_anchor_date date;
  v_minutes_from_midnight integer;
  v_workday_start_minutes integer;
  v_end_time time;
  v_recurring_lesson_id uuid;
begin
  if v_teacher_id is null then raise exception 'AUTH_REQUIRED'; end if;
  if not public.is_teacher() then raise exception 'TEACHER_REQUIRED'; end if;
  perform public.group_require_owned(p_group_id,v_teacher_id,true);
  if p_weekday is null or p_start_time is null or p_valid_from is null or p_interval_weeks is null then raise exception 'INVALID_GROUP_SERIES'; end if;

  select ts.schedule_timezone, ts.lesson_duration_minutes, ts.slot_interval_minutes
  into v_timezone, v_duration, v_slot_interval
  from public.teacher_settings ts where ts.teacher_id = v_teacher_id;
  if not found then raise exception 'TEACHER_SETTINGS_NOT_FOUND'; end if;
  if not exists (
    select 1
    from pg_catalog.pg_timezone_names tz
    where tz.name = v_timezone
  ) then
    raise exception 'INVALID_TIMEZONE';
  end if;

  if p_weekday < 1 or p_weekday > 7 then raise exception 'INVALID_WEEKDAY'; end if;

  select wh.is_working, wh.workday_start, wh.workday_end
  into v_is_working, v_workday_start, v_workday_end
  from public.teacher_working_hours wh
  where wh.teacher_id = v_teacher_id and wh.weekday = p_weekday;
  if not found or not v_is_working then raise exception 'NON_WORKING_DAY'; end if;

  if p_interval_weeks < 1 or p_interval_weeks > 52 then raise exception 'INVALID_INTERVAL_WEEKS'; end if;
  if extract(second from p_start_time) <> 0 then raise exception 'INVALID_TIME_SLOT'; end if;

  v_local_today := (now() at time zone v_timezone)::date;
  if p_valid_from < v_local_today then raise exception 'VALID_FROM_IN_PAST'; end if;
  if p_valid_until is not null and p_valid_until < p_valid_from then raise exception 'INVALID_DATE_RANGE'; end if;

  v_anchor_date := p_valid_from
    + ((p_weekday - extract(isodow from p_valid_from)::integer + 7) % 7);
  if p_valid_until is not null and v_anchor_date > p_valid_until then
    raise exception 'NO_OCCURRENCE_IN_DATE_RANGE';
  end if;

  if p_start_time < v_workday_start then raise exception 'OUTSIDE_WORKING_HOURS'; end if;
  v_end_time := p_start_time + make_interval(mins => v_duration);
  if date '2000-01-01' + p_start_time + make_interval(mins => v_duration)
       > date '2000-01-01' + v_workday_end then
    raise exception 'OUTSIDE_WORKING_HOURS';
  end if;

  v_minutes_from_midnight := extract(hour from p_start_time)::integer * 60
    + extract(minute from p_start_time)::integer;
  v_workday_start_minutes := extract(hour from v_workday_start)::integer * 60
    + extract(minute from v_workday_start)::integer;
  if mod(v_minutes_from_midnight - v_workday_start_minutes, v_slot_interval) <> 0 then
    raise exception 'INVALID_TIME_SLOT';
  end if;

  if exists (
    select 1 from public.recurring_lessons r
    where r.teacher_id = v_teacher_id
      and r.is_active = true
      and public.recurring_patterns_overlap(
        p_weekday, v_anchor_date, p_interval_weeks, p_valid_until,
        p_start_time, v_end_time,
        r.weekday, r.anchor_date, r.interval_weeks, r.valid_until,
        r.start_time, r.start_time + make_interval(mins => r.duration_minutes)
      )
  ) then
    raise exception 'RECURRING_TEACHER_CONFLICT';
  end if;

  if exists (
    select 1 from public.teacher_schedule_block_series s
    where s.teacher_id = v_teacher_id
      and s.is_active = true
      and public.recurring_patterns_overlap(
        p_weekday, v_anchor_date, p_interval_weeks, p_valid_until,
        p_start_time, v_end_time,
        s.weekday, s.anchor_date, s.interval_weeks, s.valid_until,
        s.start_time, s.end_time
      )
  ) then
    raise exception 'RECURRING_BLOCK_SERIES_CONFLICT';
  end if;

  if (select count(*) from public.group_eligible_members(p_group_id,v_anchor_date) m where m.attendance_status='expected') <
    (case when (select has_scheduled from public.lesson_groups where id=p_group_id) then 1 else 2 end)
    then raise exception 'GROUP_INSUFFICIENT_MEMBERS'; end if;
  if not exists(select 1 from public.group_rate_snapshot(p_group_id,v_anchor_date)) then raise exception 'GROUP_RATE_NOT_FOUND'; end if;

  insert into public.recurring_lessons (
    student_id, teacher_id, lesson_kind, group_id, weekday, start_time, timezone,
    duration_minutes, valid_from, valid_until, anchor_date,
    interval_weeks, meeting_url, is_active
  ) values (
    null, v_teacher_id, 'group', p_group_id, p_weekday, p_start_time, v_timezone,
    v_duration, p_valid_from, p_valid_until, v_anchor_date,
    p_interval_weeks, nullif(trim(p_meeting_url), ''), true
  ) returning id into v_recurring_lesson_id;

  return v_recurring_lesson_id;
end;
$function$;

create or replace function public.materialize_recurring_lessons_internal(
  p_recurring_lesson_id uuid,
  p_until date
)
returns table (
  created_count integer,
  existing_count integer,
  conflict_count integer,
  past_count integer
)
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_rule public.recurring_lessons%rowtype;
  v_today date;
  v_date date;
  v_starts_at timestamptz;
  v_ends_at timestamptz;
  v_created integer := 0;
  v_existing integer := 0;
  v_conflicts integer := 0;
  v_past integer := 0;
begin
  if p_until is null then raise exception 'UNTIL_REQUIRED'; end if;

  select * into v_rule from public.recurring_lessons r where r.id=p_recurring_lesson_id;
  if not found then raise exception 'RECURRING_LESSON_NOT_FOUND'; end if;
  perform public.group_teacher_lock(v_rule.teacher_id);
  select * into v_rule from public.recurring_lessons r where r.id=p_recurring_lesson_id for update;

  if not found then raise exception 'RECURRING_LESSON_NOT_FOUND'; end if;
  if not v_rule.is_active then raise exception 'RECURRING_LESSON_INACTIVE'; end if;

  perform pg_catalog.pg_advisory_xact_lock(
    pg_catalog.hashtextextended(v_rule.teacher_id::text, 0)
  );

  v_today := (now() at time zone v_rule.timezone)::date;

  for v_date in
    select occurrence_date
    from public.get_recurring_occurrence_dates(
      v_rule.weekday,
      v_rule.anchor_date,
      v_rule.interval_weeks,
      v_rule.valid_from,
      v_rule.valid_until,
      greatest(v_today, v_rule.valid_from),
      p_until
    )
  loop
    v_starts_at := (v_date::timestamp + v_rule.start_time) at time zone v_rule.timezone;
    v_ends_at := v_starts_at + make_interval(mins => v_rule.duration_minutes);

    if v_starts_at <= now() then
      v_past := v_past + 1;
      continue;
    end if;

    if exists (
      select 1
      from public.lessons l
      where l.recurring_lesson_id = v_rule.id
        and l.occurrence_date = v_date
    ) then
      v_existing := v_existing + 1;
      continue;
    end if;

    if exists (
      select 1
      from public.teacher_schedule_blocks b
      where b.teacher_id = v_rule.teacher_id
        and not b.is_cancelled
        and b.starts_at < v_ends_at
        and b.ends_at > v_starts_at
    ) or public.is_teacher_recurring_blocked(
      v_rule.teacher_id, v_starts_at, v_ends_at, null
    ) then
      v_conflicts := v_conflicts + 1;
      continue;
    end if;

    if public.is_teacher_recurring_lesson_reserved(
      v_rule.teacher_id,
      v_starts_at,
      v_ends_at,
      v_rule.id
    ) then
      v_conflicts := v_conflicts + 1;
      continue;
    end if;

    if exists (
      select 1
      from public.lessons l
      where l.teacher_id = v_rule.teacher_id
        and l.status <> 'cancelled'::public.lesson_status
        and l.starts_at < v_ends_at
        and l.ends_at > v_starts_at
    ) or exists (
      select 1
      from public.lessons l
      where l.student_id = v_rule.student_id
        and l.status <> 'cancelled'::public.lesson_status
        and l.starts_at < v_ends_at
        and l.ends_at > v_starts_at
    ) then
      v_conflicts := v_conflicts + 1;
      continue;
    end if;

    begin
      if v_rule.lesson_kind='group' then
        perform public.group_insert_occurrence(v_rule.group_id,v_rule.teacher_id,v_date,v_starts_at,
          v_rule.duration_minutes,v_rule.timezone,v_rule.meeting_url,v_rule.id);
      else
      insert into public.lessons (
        student_id,
        teacher_id,
        recurring_lesson_id,
        occurrence_date,
        starts_at,
        ends_at,
        duration_minutes,
        status,
        meeting_url
      ) values (
        v_rule.student_id,
        v_rule.teacher_id,
        v_rule.id,
        v_date,
        v_starts_at,
        v_ends_at,
        v_rule.duration_minutes,
        'scheduled',
        v_rule.meeting_url
      );
      end if;
      v_created := v_created + 1;
    exception
      when exclusion_violation or unique_violation then
        v_conflicts := v_conflicts + 1;
      when raise_exception then
        if v_rule.lesson_kind='group' and sqlerrm in ('GROUP_INSUFFICIENT_MEMBERS','GROUP_RATE_NOT_FOUND','GROUP_ARCHIVED','LESSON_TIME_CONFLICT','SCHEDULE_BLOCK_CONFLICT') then
          v_conflicts:=v_conflicts+1;
          perform public.group_notify(v_rule.teacher_id,null,v_rule.id::text||':'||v_date||':'||sqlerrm,
            'generationSkipped',jsonb_build_object('groupId',v_rule.group_id,'seriesId',v_rule.id,'date',v_date,'reason',sqlerrm));
        else raise; end if;
    end;
  end loop;

  return query select v_created, v_existing, v_conflicts, v_past;
end;
$function$;

create or replace function public.process_lesson_outcome_automation()
returns jsonb
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_activated_at timestamptz;
  v_cancellation_result jsonb;
  v_reminders integer := 0;
  v_group_reminders integer := 0;
  v_auto_missed integer := 0;
  v_lesson public.lessons%rowtype;
begin
  select s.activated_at
  into v_activated_at
  from public.lesson_outcome_automation_state s
  where s.singleton = true;

  if v_activated_at is null then
    v_activated_at := now();
  end if;

  v_cancellation_result := public.process_started_lesson_cancellation_requests(null);

  insert into public.notifications (
    user_id,
    type,
    lesson_id,
    title_key,
    body_key,
    data
  )
  select
    l.teacher_id,
    'lesson_outcome_required'::public.notification_type,
    l.id,
    'notifications.lessonOutcomeRequired.title',
    'notifications.lessonOutcomeRequired.body',
    jsonb_build_object(
      'lessonId', l.id,
      'startsAt', l.starts_at,
      'endsAt', l.ends_at,
      'durationMinutes', l.duration_minutes,
      'autoMissedAt', l.ends_at + interval '18 hours',
      'graceHours', 18,
      'priceAmountMinor', l.price_amount_minor,
      'priceCurrency', l.price_currency
    )
  from public.lessons l
  where l.lesson_kind='individual' and l.status = 'scheduled'::public.lesson_status
    and l.ends_at <= now()
    and l.ends_at >= v_activated_at
    and l.ends_at > now() - interval '18 hours'
  on conflict do nothing;

  get diagnostics v_reminders = row_count;

  for v_lesson in
    select l.*
    from public.lessons l
    where l.lesson_kind='individual' and l.status = 'scheduled'::public.lesson_status
      and l.ends_at <= now() - interval '18 hours'
      and l.ends_at >= v_activated_at
    order by l.ends_at
    for update skip locked
  loop
    begin
      if v_lesson.price_amount_minor is null
         or v_lesson.price_currency is null
         or v_lesson.price_rate_id is null then
        continue;
      end if;

      -- Race protection: if a request reached starts_at since the first worker
      -- pass, process it before auto-missed.
      perform public.process_started_lesson_cancellation_requests(v_lesson.id);

      if not exists (
        select 1
        from public.lessons l2
        where l2.id = v_lesson.id
          and l2.status = 'scheduled'::public.lesson_status
      ) then
        continue;
      end if;

      update public.lessons
      set
        status = 'missed'::public.lesson_status,
        missed_at = now(),
        completed_at = null,
        updated_at = now()
      where id = v_lesson.id
        and status = 'scheduled'::public.lesson_status;

      if not found then
        continue;
      end if;

      perform public.set_lesson_finance_charge_state(
        v_lesson.id,
        true,
        'auto_missed_after_18_hours',
        v_lesson.starts_at
      );

      update public.notifications
      set is_read = true
      where user_id = v_lesson.teacher_id
        and lesson_id = v_lesson.id
        and type = 'lesson_outcome_required'::public.notification_type
        and is_read = false;

      insert into public.notifications (
        user_id,
        type,
        lesson_id,
        title_key,
        body_key,
        data
      )
      values (
        v_lesson.student_id,
        'lesson_status_changed'::public.notification_type,
        v_lesson.id,
        'notifications.lessonStatusChanged.missed.title',
        'notifications.lessonStatusChanged.missed.body',
        jsonb_build_object(
          'lessonId', v_lesson.id,
          'startsAt', v_lesson.starts_at,
          'durationMinutes', v_lesson.duration_minutes,
          'oldStatus', 'scheduled',
          'newStatus', 'missed',
          'automatic', true
        )
      );

      insert into public.notifications (
        user_id,
        type,
        lesson_id,
        title_key,
        body_key,
        data
      )
      values (
        v_lesson.teacher_id,
        'lesson_auto_missed'::public.notification_type,
        v_lesson.id,
        'notifications.lessonAutoMissed.title',
        'notifications.lessonAutoMissed.body',
        jsonb_build_object(
          'lessonId', v_lesson.id,
          'startsAt', v_lesson.starts_at,
          'endsAt', v_lesson.ends_at,
          'durationMinutes', v_lesson.duration_minutes,
          'graceHours', 18,
          'priceAmountMinor', v_lesson.price_amount_minor,
          'priceCurrency', v_lesson.price_currency
        )
      )
      on conflict do nothing;

      v_auto_missed := v_auto_missed + 1;
    exception
      when others then
        raise warning 'Lesson outcome automation skipped lesson %: %',
          v_lesson.id, sqlerrm;
    end;
  end loop;

  insert into public.notifications(user_id,type,lesson_id,title_key,body_key,data)
  select l.teacher_id,'group_lesson_event',l.id,'notifications.group.outcomeRequired.title',
    'notifications.group.outcomeRequired.body',
    jsonb_build_object('groupEventKey',l.id::text||':outcomeRequired','lessonId',l.id,'endsAt',l.ends_at)
  from public.lessons l where l.lesson_kind='group' and l.status='scheduled' and l.ends_at<=now()
  on conflict do nothing;
  get diagnostics v_group_reminders = row_count;

  return jsonb_build_object(
    'earlyAutoCancelled', coalesce((v_cancellation_result ->> 'earlyCancelled')::integer, 0),
    'latePaymentPending', coalesce((v_cancellation_result ->> 'latePaymentPending')::integer, 0),
    'createdReminders', v_reminders + v_group_reminders,
    'groupOutcomeReminders', v_group_reminders,
    'autoMissedLessons', v_auto_missed,
    'processedAt', now()
  );
end;
$function$;

CREATE OR REPLACE FUNCTION public.create_assignment(p_student_id uuid, p_title text, p_description text DEFAULT NULL::text, p_due_date date DEFAULT NULL::date, p_lesson_id uuid DEFAULT NULL::uuid, p_material_ids uuid[] DEFAULT '{}'::uuid[])
 RETURNS uuid
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_teacher_id uuid := auth.uid();
  v_assignment_id uuid;
  v_material_id uuid;
begin
  if v_teacher_id is null then raise exception 'AUTH_REQUIRED'; end if;
  if not public.is_teacher() then raise exception 'TEACHER_REQUIRED'; end if;
  if nullif(trim(p_title),'') is null or char_length(trim(p_title)) > 200 then raise exception 'INVALID_TITLE'; end if;

  if not public.is_my_active_student(p_student_id) then
    raise exception 'STUDENT_NOT_FOUND';
  end if;

  if p_lesson_id is not null and not exists (
    select 1 from public.lessons l where l.id=p_lesson_id and l.teacher_id=v_teacher_id and (l.student_id=p_student_id or (l.lesson_kind='group' and exists(select 1 from public.lesson_participants gp where gp.lesson_id=l.id and gp.student_id=p_student_id and gp.teacher_id=v_teacher_id and gp.attendance_status<>'withdrawn')))
  ) then raise exception 'LESSON_NOT_FOUND'; end if;

  if exists (
    select 1 from unnest(coalesce(p_material_ids,'{}'::uuid[])) x(id)
    where not exists (select 1 from public.materials m where m.id=x.id and m.teacher_id=v_teacher_id)
  ) then raise exception 'MATERIAL_NOT_FOUND'; end if;

  if exists (
    select 1 from unnest(coalesce(p_material_ids, '{}'::uuid[])) x(id)
    where not exists (
      select 1 from public.student_materials sm
      join public.materials m on m.id = sm.material_id
      where sm.material_id = x.id and sm.student_id = p_student_id
        and sm.revoked_at is null and m.archived_at is null
        and m.teacher_id = v_teacher_id
    )
  ) then raise exception 'MATERIAL_NOT_SHARED'; end if;

  insert into public.assignments(teacher_id, student_id, lesson_id, title, description, due_date)
  values (v_teacher_id, p_student_id, p_lesson_id, trim(p_title), nullif(trim(p_description),''), p_due_date)
  returning id into v_assignment_id;

  foreach v_material_id in array coalesce(p_material_ids,'{}'::uuid[]) loop
    insert into public.assignment_materials(assignment_id, material_id) values(v_assignment_id,v_material_id) on conflict do nothing;
  end loop;

  insert into public.notifications(user_id, type, title_key, body_key, data)
  values (p_student_id, 'assignment_created', 'notifications.assignmentCreated.title', 'notifications.assignmentCreated.body', jsonb_build_object('assignmentId',v_assignment_id,'assignmentTitle',trim(p_title)));

  return v_assignment_id;
end;
$function$;

CREATE OR REPLACE FUNCTION public.update_assignment(p_assignment_id uuid, p_student_id uuid, p_title text, p_description text DEFAULT NULL::text, p_due_date date DEFAULT NULL::date, p_lesson_id uuid DEFAULT NULL::uuid, p_material_ids uuid[] DEFAULT '{}'::uuid[])
 RETURNS void
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
declare
  v_teacher_id uuid := auth.uid();
  v_status public.assignment_status;
  v_existing_student_id uuid;
  v_material_id uuid;
begin
  if v_teacher_id is null then
    raise exception 'AUTH_REQUIRED';
  end if;

  if not public.is_teacher() then
    raise exception 'TEACHER_REQUIRED';
  end if;

  select a.status, a.student_id
  into v_status, v_existing_student_id
  from public.assignments a
  where a.id = p_assignment_id
    and a.teacher_id = v_teacher_id
  for update;

  if not found then
    raise exception 'ASSIGNMENT_NOT_FOUND';
  end if;

  if v_existing_student_id is distinct from p_student_id then
    raise exception 'ASSIGNMENT_STUDENT_IMMUTABLE';
  end if;

  if v_status = 'completed' then
    raise exception 'ASSIGNMENT_COMPLETED';
  end if;

  if nullif(trim(p_title), '') is null
    or char_length(trim(p_title)) > 200 then
    raise exception 'INVALID_TITLE';
  end if;

  if not public.is_my_active_student(p_student_id) then
    raise exception 'STUDENT_NOT_FOUND';
  end if;

  if p_lesson_id is not null and not exists (
    select 1
    from public.lessons l
    where l.id = p_lesson_id
      and l.teacher_id = v_teacher_id
      and (l.student_id=p_student_id or (l.lesson_kind='group' and exists(select 1 from public.lesson_participants gp where gp.lesson_id=l.id and gp.student_id=p_student_id and gp.teacher_id=v_teacher_id and gp.attendance_status<>'withdrawn')))
  ) then
    raise exception 'LESSON_NOT_FOUND';
  end if;

  if exists (
    select 1
    from unnest(coalesce(p_material_ids, '{}'::uuid[])) x(id)
    where not exists (
      select 1
      from public.materials m
      where m.id = x.id
        and m.teacher_id = v_teacher_id
    )
  ) then
    raise exception 'MATERIAL_NOT_FOUND';
  end if;

  -- Existing revoked links can remain in the assignment history when unchanged.
  -- Any newly added material requires an active grant.
  if exists (
    select 1 from unnest(coalesce(p_material_ids, '{}'::uuid[])) x(id)
    where not exists (
      select 1 from public.assignment_materials am
      where am.assignment_id = p_assignment_id and am.material_id = x.id
    )
    and not exists (
      select 1 from public.student_materials sm
      join public.materials m on m.id = sm.material_id
      where sm.material_id = x.id and sm.student_id = p_student_id
        and sm.revoked_at is null and m.archived_at is null
        and m.teacher_id = v_teacher_id
    )
  ) then raise exception 'MATERIAL_NOT_SHARED'; end if;

  update public.assignments
  set student_id = p_student_id,
      lesson_id = p_lesson_id,
      title = trim(p_title),
      description = nullif(trim(p_description), ''),
      due_date = p_due_date,
      updated_at = now()
  where id = p_assignment_id;

  delete from public.assignment_materials
  where assignment_id = p_assignment_id;

  foreach v_material_id in array coalesce(p_material_ids, '{}'::uuid[]) loop
    insert into public.assignment_materials(assignment_id, material_id)
    values (p_assignment_id, v_material_id)
    on conflict do nothing;

  end loop;
end;
$function$;

revoke all on function public.create_group_recurring_rule(uuid,smallint,time,date,date,text,smallint) from public,anon,authenticated;

create or replace function public.create_group_recurring_series(
 p_group_id uuid,p_weekday smallint,p_start_time time,p_valid_from date,
 p_valid_until date default null,p_meeting_url text default null,p_interval_weeks smallint default 1)
returns table(recurring_lesson_id uuid,created_count integer,existing_count integer,conflict_count integer,past_count integer)
language plpgsql security definer set search_path='' as $$
declare v_teacher uuid:=public.group_assert_teacher(); v_rule uuid; v_until date; v_timezone text; v_horizon smallint;
begin
 v_rule:=public.create_group_recurring_rule(p_group_id,p_weekday,p_start_time,p_valid_from,p_valid_until,p_meeting_url,p_interval_weeks);
 select schedule_timezone,recurring_generation_horizon_weeks into strict v_timezone,v_horizon
 from public.teacher_settings where teacher_id=v_teacher;
 v_until:=coalesce(p_valid_until, (now() at time zone v_timezone)::date+coalesce(v_horizon,8)*7);
 return query select v_rule,x.created_count,x.existing_count,x.conflict_count,x.past_count
 from public.materialize_recurring_lessons_internal(v_rule,v_until) x;
end $$;

create or replace function public.cancel_group_recurring_future(p_lesson_id uuid,p_reason text)
returns integer language plpgsql security definer set search_path='' as $$
declare v_teacher uuid:=public.group_assert_teacher(); v public.lessons%rowtype; v_rule public.recurring_lessons%rowtype; v_id uuid; v_count integer:=0;
begin
 v:=public.group_require_lesson(p_lesson_id,v_teacher);
 if v.recurring_lesson_id is null or v.occurrence_date is null then raise exception 'NOT_RECURRING_LESSON'; end if;
 if v.starts_at<=now() or v.status<>'scheduled' then raise exception 'GROUP_LESSON_NOT_EDITABLE'; end if;
 select * into strict v_rule from public.recurring_lessons where id=v.recurring_lesson_id and teacher_id=v_teacher and lesson_kind='group' for update;
 if v.occurrence_date<=v_rule.valid_from then
  update public.recurring_lessons set is_active=false,updated_at=now() where id=v_rule.id;
 else
  update public.recurring_lessons set valid_until=v.occurrence_date-1,updated_at=now() where id=v_rule.id;
 end if;
 for v_id in select id from public.lessons where recurring_lesson_id=v_rule.id and occurrence_date>=v.occurrence_date
   and status='scheduled' and starts_at>now() order by starts_at,id loop
   perform public.cancel_group_lesson(v_id,gen_random_uuid(),p_reason);
   v_count:=v_count+1;
 end loop;
 return v_count;
end $$;

create or replace function public.edit_group_recurring_future(p_lesson_id uuid,p_weekday smallint,p_start_time time,
 p_interval_weeks smallint,p_valid_until date default null,p_meeting_url text default null)
returns table(recurring_lesson_id uuid,created_count integer,existing_count integer,conflict_count integer,past_count integer)
language plpgsql security definer set search_path='' as $$
declare v_teacher uuid:=public.group_assert_teacher(); v public.lessons%rowtype;
begin
 v:=public.group_require_lesson(p_lesson_id,v_teacher);
 perform public.cancel_group_recurring_future(p_lesson_id,'group_series_edited');
 return query select * from public.create_group_recurring_series(v.group_id,p_weekday,p_start_time,
  greatest(v.occurrence_date,public.get_teacher_local_date(v_teacher)),p_valid_until,p_meeting_url,p_interval_weeks);
end $$;

create or replace function public.list_teacher_projected_group_lessons(p_from date,p_until date)
returns table(recurring_lesson_id uuid,group_id uuid,group_name text,occurrence_date date,starts_at timestamptz,ends_at timestamptz)
language plpgsql stable security definer set search_path='' as $$
begin
 if not public.is_teacher() or auth.uid() is null then raise exception 'TEACHER_REQUIRED'; end if;
 if p_from is null or p_until is null or p_until<p_from or p_until-p_from>31 then raise exception 'INVALID_DATE_RANGE'; end if;
 return query select r.id,r.group_id,g.name,o.occurrence_date,x.starts_at,x.starts_at+make_interval(mins=>r.duration_minutes)
 from public.recurring_lessons r join public.lesson_groups g on g.id=r.group_id
 cross join lateral public.get_recurring_occurrence_dates(r.weekday,r.anchor_date,r.interval_weeks,r.valid_from,r.valid_until,p_from,p_until) o
 cross join lateral (select (o.occurrence_date+r.start_time) at time zone r.timezone as starts_at) x
 where r.teacher_id=auth.uid() and r.lesson_kind='group' and r.is_active and not g.is_archived
 and not exists(select 1 from public.lessons l where l.recurring_lesson_id=r.id and l.occurrence_date=o.occurrence_date)
 and not exists(select 1 from public.lessons l where l.teacher_id=r.teacher_id and l.status<>'cancelled'
  and l.starts_at<x.starts_at+make_interval(mins=>r.duration_minutes) and l.ends_at>x.starts_at)
 and not exists(select 1 from public.teacher_schedule_blocks b where b.teacher_id=r.teacher_id and not b.is_cancelled
  and b.starts_at<x.starts_at+make_interval(mins=>r.duration_minutes) and b.ends_at>x.starts_at)
 and not public.is_teacher_recurring_blocked(r.teacher_id,x.starts_at,x.starts_at+make_interval(mins=>r.duration_minutes),null)
 order by x.starts_at;
end $$;

-- Lifecycle integration. Pause or inactivation affects only the member, not
-- the shared lesson/series. Re-activation after inactive needs a new membership.
create or replace function public.sync_group_learning_lifecycle()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_group uuid; v_today date; v_lesson record;
begin
 if not exists(select 1 from public.group_memberships m where m.teacher_id=new.teacher_id and m.student_id=new.student_id
    and (m.effective_to is null or m.effective_to>=public.get_teacher_local_date(new.teacher_id))) then return new; end if;
 perform public.group_teacher_lock(new.teacher_id);
 v_today:=public.get_teacher_local_date(new.teacher_id);
 if not new.is_active or new.learning_status='inactive' then
  update public.group_memberships set effective_to=greatest(effective_from,v_today),updated_at=now()
    where teacher_id=new.teacher_id and student_id=new.student_id and (effective_to is null or effective_to>v_today);
 end if;
 for v_lesson in select distinct l.id,l.starts_at,l.group_id from public.lessons l
  join public.lesson_participants p on p.lesson_id=l.id where p.teacher_id=new.teacher_id and p.student_id=new.student_id
  and l.status='scheduled' and l.starts_at>now() order by l.starts_at,l.id loop
  begin
    perform public.group_refresh_roster(v_lesson.id);
  exception when exclusion_violation then
    -- Resume may conflict with another appointment. Do not overwrite a
    -- previous opt-out or silently rebook; teacher gets explicit notice.
    perform public.group_notify(new.teacher_id,v_lesson.id,v_lesson.id::text||':resumeConflict:'||new.student_id,
     'resumeConflict',jsonb_build_object('lessonId',v_lesson.id,'studentId',new.student_id));
  end;
 end loop;
 return new;
end $$;
revoke all on function public.sync_group_learning_lifecycle() from public,anon,authenticated;
create trigger zz_sync_group_learning_lifecycle after update of learning_status,pause_from,pause_until,is_active
 on public.teacher_students for each row when(old.learning_status is distinct from new.learning_status or old.pause_from is distinct from new.pause_from
 or old.pause_until is distinct from new.pause_until or old.is_active is distinct from new.is_active)
 execute function public.sync_group_learning_lifecycle();

revoke all on function public.create_group_recurring_series(uuid,smallint,time,date,date,text,smallint),
 public.cancel_group_recurring_future(uuid,text),public.edit_group_recurring_future(uuid,smallint,time,smallint,date,text),
 public.list_teacher_projected_group_lessons(date,date) from public,anon,authenticated;
grant execute on function public.create_group_recurring_series(uuid,smallint,time,date,date,text,smallint),
 public.cancel_group_recurring_future(uuid,text),public.edit_group_recurring_future(uuid,smallint,time,smallint,date,text),
 public.list_teacher_projected_group_lessons(date,date) to authenticated;
create or replace function public.enforce_assignment_lesson_due_date()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_date date;
begin
  if new.lesson_id is not null then
    select (l.starts_at at time zone coalesce(l.group_timezone,ts.schedule_timezone,'Europe/Kyiv'))::date
      into v_date
    from public.lessons l
    left join public.teacher_settings ts on ts.teacher_id = l.teacher_id
    where l.id = new.lesson_id
      and l.teacher_id = new.teacher_id
      and (l.student_id=new.student_id or (l.lesson_kind='group' and exists(
        select 1 from public.lesson_participants gp where gp.lesson_id=l.id and gp.student_id=new.student_id
        and gp.teacher_id=new.teacher_id)));
    if not found then raise exception 'LESSON_NOT_FOUND'; end if;
    new.due_date := v_date;
  end if;
  return new;
end $$;



-- Preserve one-hour assignment reminder timing for group-linked individual work.
create or replace function public.dispatch_due_assignment_reminders()
returns integer language plpgsql security definer set search_path = '' as $$
declare
  v_now timestamptz := now();
  v_today date := (now() at time zone 'Europe/Kyiv')::date;
  v_count integer := 0;
  v_assignment record;
begin
  if session_user not in ('postgres','supabase_admin') then
    raise exception 'ACCESS_DENIED';
  end if;

  for v_assignment in
    select a.id, a.student_id, a.title, a.due_date
    from public.assignments a
    left join public.lessons l on l.id = a.lesson_id
      and l.status = 'scheduled'
      and (l.student_id = a.student_id or (l.lesson_kind='group' and exists(
        select 1 from public.lesson_participants gp where gp.lesson_id=l.id
        and gp.teacher_id=a.teacher_id and gp.student_id=a.student_id
        and gp.attendance_status='expected')))
    where a.status = 'assigned' and a.due_date = v_today
      and public.assignment_reminder_eligible_at(a.due_date, l.starts_at, v_now)
      and exists (select 1 from public.teacher_students ts
        where ts.teacher_id = a.teacher_id and ts.student_id = a.student_id
          and ts.is_active = true and ts.learning_status = 'active')
      and not exists (select 1 from public.assignment_reminder_events e
        where e.assignment_id = a.id and e.due_date = a.due_date)
    for update of a skip locked
  loop
    insert into public.assignment_reminder_events(assignment_id,student_id,due_date)
    values(v_assignment.id,v_assignment.student_id,v_assignment.due_date)
    on conflict do nothing;
    if found then
      insert into public.notifications(user_id,type,title_key,body_key,data)
      values(v_assignment.student_id,'assignment_due_reminder',
        'notifications.assignmentDue.title',
        'notifications.assignmentDue.body',
        jsonb_build_object('assignmentId',v_assignment.id,
          'assignmentTitle',v_assignment.title,'dueDate',v_assignment.due_date));
      v_count := v_count + 1;
    end if;
  end loop;
  return v_count;
end $$;

create or replace function public.resync_assignment_due_on_lesson_move()
returns trigger language plpgsql security definer set search_path='' as $$
begin
  if new.starts_at is distinct from old.starts_at then
    update public.assignments a set due_date=(new.starts_at at time zone coalesce(
      new.group_timezone,(select ts.schedule_timezone from public.teacher_settings ts where ts.teacher_id=new.teacher_id),
      'Europe/Kyiv'))::date,updated_at=now()
    where a.lesson_id=new.id and a.status='assigned';
  end if;
  return new;
end $$;

commit;
notify pgrst, 'reload schema';
