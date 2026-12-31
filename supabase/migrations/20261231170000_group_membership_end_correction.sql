-- III-A acceptance correction. Change/cancel only a not-yet-effective membership end.
-- The existing membership id and its historical lesson/settlement references remain intact.
begin;

create or replace function public.correct_group_membership_end(
  p_membership_id uuid,
  p_expected_effective_to date,
  p_effective_to date
)
returns uuid
language plpgsql security definer set search_path='' as $$
declare
  v_teacher uuid:=public.group_assert_teacher();
  v_member public.group_memberships%rowtype;
  v_today date;
begin
  select * into v_member from public.group_memberships
  where id=p_membership_id and teacher_id=v_teacher;
  if not found then raise exception 'GROUP_MEMBERSHIP_NOT_FOUND'; end if;

  perform public.group_require_owned(v_member.group_id,v_teacher,true);
  select * into strict v_member from public.group_memberships
  where id=p_membership_id and teacher_id=v_teacher for update;
  v_today:=public.get_teacher_local_date(v_teacher);

  -- Optimistic precondition: do not silently overwrite a change in another tab.
  if v_member.effective_to is distinct from p_expected_effective_to then
    raise exception 'GROUP_MEMBERSHIP_END_STALE';
  end if;
  -- Open memberships use set_group_membership to schedule their first end.
  -- Past/effective ends and cancelled zero-length memberships are historical.
  if v_member.effective_to is null or v_member.effective_to<=v_today
     or v_member.effective_to<=v_member.effective_from then
    raise exception 'GROUP_MEMBERSHIP_END_NOT_EDITABLE';
  end if;
  if p_effective_to is not null and (p_effective_to<v_today or p_effective_to<v_member.effective_from) then
    raise exception 'GROUP_MEMBERSHIP_DATE_IN_PAST';
  end if;
  if p_effective_to is not distinct from v_member.effective_to then
    return v_member.id;
  end if;

  if not exists(
    select 1 from public.teacher_students r join public.profiles p on p.id=r.student_id
    where r.teacher_id=v_teacher and r.student_id=v_member.student_id and r.is_active
      and p.is_active and r.learning_status<>'inactive' and p.role='student'
  ) then raise exception 'STUDENT_NOT_FOUND'; end if;

  begin
    update public.group_memberships set effective_to=p_effective_to,updated_at=now()
    where id=v_member.id;
  exception when exclusion_violation then
    raise exception 'GROUP_MEMBERSHIP_OVERLAP';
  end;

  -- Uses the established roster/reservation logic. No changes to started,
  -- finished or cancelled lessons. A conflict aborts the whole RPC transaction.
  begin
    perform public.group_refresh_future_rosters(v_member.group_id);
  exception when exclusion_violation then
    raise exception 'LESSON_TIME_CONFLICT';
  end;

  -- Record each successful correction; the existing notification event history
  -- preserves the previous and new intended date. No event for a no-op.
  perform public.group_notify(
    v_member.student_id,null,v_member.id::text||':end-correction:'||pg_catalog.gen_random_uuid()::text,
    case when p_effective_to is null then 'membershipEndCancelled' else 'membershipEndChanged' end,
    jsonb_build_object('groupId',v_member.group_id,'membershipId',v_member.id,
      'previousEffectiveTo',v_member.effective_to,'effectiveFrom',p_effective_to)
  );
  return v_member.id;
end $$;

revoke all on function public.correct_group_membership_end(uuid,date,date) from public,anon,authenticated;
grant execute on function public.correct_group_membership_end(uuid,date,date) to authenticated;
commit;
