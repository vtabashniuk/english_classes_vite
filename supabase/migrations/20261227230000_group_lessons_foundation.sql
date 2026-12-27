-- Gate S0.7, approved D01-D09. Additive schema; preserve all legacy rows.
begin;
create table public.lesson_groups (
  id uuid primary key default gen_random_uuid(),
  teacher_id uuid not null references public.profiles(id) on delete restrict,
  name text not null check (char_length(btrim(name)) between 1 and 100),
  description text check (description is null or char_length(description) <= 2000),
  is_archived boolean not null default false,
  has_scheduled boolean not null default false,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  unique(id,teacher_id)
);
create unique index lesson_groups_active_name_idx on public.lesson_groups(teacher_id,lower(btrim(name))) where not is_archived;

create table public.group_memberships (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null,
  teacher_id uuid not null,
  student_id uuid not null,
  effective_from date not null,
  effective_to date,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  foreign key(group_id,teacher_id) references public.lesson_groups(id,teacher_id) on delete restrict,
  foreign key(teacher_id,student_id) references public.teacher_students(teacher_id,student_id) on delete restrict,
  unique(id,group_id,teacher_id,student_id),
  check(effective_to is null or effective_to >= effective_from),
  exclude using gist (group_id with =,student_id with =,daterange(effective_from,effective_to,'[)') with &&)
);
create index group_memberships_student_idx on public.group_memberships(teacher_id,student_id,effective_from);
create table public.group_rate_versions (
  id uuid primary key default gen_random_uuid(),
  group_id uuid not null,
  teacher_id uuid not null,
  effective_from date not null,
  effective_to date,
  currency public.finance_currency not null,
  standard_amount_per_person_minor bigint not null check(standard_amount_per_person_minor between 1 and 100000000000),
  created_at timestamptz not null default now(),
  foreign key(group_id,teacher_id) references public.lesson_groups(id,teacher_id) on delete restrict,
  unique(id,group_id,teacher_id),
  check(effective_to is null or effective_to >= effective_from),
  exclude using gist (group_id with =, daterange(effective_from,effective_to,'[)') with &&)
);
create table public.group_rate_tiers (
  rate_version_id uuid not null references public.group_rate_versions(id) on delete restrict,
  present_count integer not null check(present_count between 1 and 500),
  amount_per_person_minor bigint not null check(amount_per_person_minor between 1 and 100000000000),
  primary key(rate_version_id,present_count)
);

alter table public.recurring_lessons alter column student_id drop not null,
  add column lesson_kind text not null default 'individual',
  add column group_id uuid,
  add constraint recurring_lessons_kind_check check(
    (lesson_kind='individual' and student_id is not null and group_id is null)
    or (lesson_kind='group' and student_id is null and group_id is not null)),
  add foreign key(group_id,teacher_id) references public.lesson_groups(id,teacher_id) on delete restrict,
  add unique(id,teacher_id,group_id);
alter table public.lessons alter column student_id drop not null,
  add column lesson_kind text not null default 'individual',
  add column group_id uuid,
  add column group_rate_version_id uuid,
  add column group_timezone text,
  add column group_standard_amount_minor bigint,
  add column group_currency public.finance_currency,
  add column group_tiers_snapshot jsonb,
  add column group_revision integer not null default 0 check(group_revision >= 0),
  add column group_edit_version bigint not null default 0 check(group_edit_version >= 0),
  add constraint lessons_kind_check check(
    (lesson_kind='individual' and student_id is not null and group_id is null
      and group_rate_version_id is null and group_currency is null and group_timezone is null
      and group_standard_amount_minor is null and group_tiers_snapshot is null
      and group_revision=0 and group_edit_version=0)
    or (lesson_kind='group' and student_id is null and group_id is not null
      and group_rate_version_id is not null and group_currency is not null and group_timezone is not null
      and group_standard_amount_minor is not null and group_standard_amount_minor > 0
      and group_tiers_snapshot is not null and jsonb_typeof(group_tiers_snapshot)='object'
      and price_rate_id is null and price_amount_minor is null and price_currency is null)),
  add foreign key(group_id,teacher_id) references public.lesson_groups(id,teacher_id) on delete restrict,
  add foreign key(group_rate_version_id,group_id,teacher_id) references public.group_rate_versions(id,group_id,teacher_id) on delete restrict,
  add foreign key(recurring_lesson_id,teacher_id,group_id) references public.recurring_lessons(id,teacher_id,group_id) on delete restrict,
  add unique(id,teacher_id,group_id);
create index lessons_group_idx on public.lessons(group_id,starts_at) where lesson_kind='group';
create index recurring_lessons_group_idx on public.recurring_lessons(group_id) where lesson_kind='group';

create table public.lesson_participants (
  id uuid primary key default gen_random_uuid(),
  lesson_id uuid not null,
  group_id uuid not null,
  teacher_id uuid not null,
  student_id uuid not null,
  membership_id uuid not null,
  attendance_status text not null default 'expected'
    check(attendance_status in ('expected','present','absent','excused_early','excused_late','paused','withdrawn')),
  attendance_reason text check(attendance_reason is null or char_length(attendance_reason)<=500),
  opted_out_at timestamptz,
  opt_out_free_hours integer,
  opt_out_lesson_starts_at timestamptz,
  check((opted_out_at is null and opt_out_free_hours is null and opt_out_lesson_starts_at is null)
      or (opted_out_at is not null and opt_out_free_hours is not null and opt_out_free_hours>=0
       and opt_out_lesson_starts_at is not null)),
  updated_at timestamptz not null default now(),
  created_at timestamptz not null default now(),
  unique(lesson_id,student_id),
  unique(id,lesson_id,teacher_id,student_id),
  foreign key(lesson_id,teacher_id,group_id) references public.lessons(id,teacher_id,group_id) on delete restrict,
  foreign key(membership_id,group_id,teacher_id,student_id) references public.group_memberships(id,group_id,teacher_id,student_id) on delete restrict
);
create index lesson_participants_student_idx on public.lesson_participants(teacher_id,student_id,lesson_id);

-- One reservation per actual learner/occurrence, including individual lessons.
-- Exclusion constraint arbitrates concurrent writes across both lesson types.
-- No mutable group balance; this table is only an internal time projection.
create table public.student_lesson_reservations (
  lesson_id uuid not null references public.lessons(id) on delete cascade,
  student_id uuid not null references public.profiles(id) on delete cascade,
  starts_at timestamptz not null,
  ends_at timestamptz not null check(ends_at>starts_at),
  primary key(lesson_id,student_id),
  exclude using gist(student_id with =,tstzrange(starts_at,ends_at,'[)') with &&)
);
insert into public.student_lesson_reservations(lesson_id,student_id,starts_at,ends_at)
select id,student_id,starts_at,ends_at from public.lessons where status<>'cancelled';

create table public.group_settlement_revisions (
  id uuid primary key default gen_random_uuid(),
  lesson_id uuid not null,
  teacher_id uuid not null,
  group_id uuid not null,
  revision integer not null check(revision>0),
  request_key uuid not null,
  request_payload jsonb not null,
  previous_revision integer,
  result_status public.lesson_status not null check(result_status in ('completed','missed','cancelled')),
  present_count integer not null check(present_count>=0),
  rate_version_id uuid not null,
  currency public.finance_currency not null,
  per_present_minor bigint not null check(per_present_minor>=0),
  reason text check(reason is null or char_length(reason)<=500),
  finalized_at timestamptz not null default now(),
  unique(lesson_id,revision),unique(lesson_id,request_key),unique(id,lesson_id,teacher_id),
  foreign key(lesson_id,teacher_id,group_id) references public.lessons(id,teacher_id,group_id) on delete restrict,
  foreign key(rate_version_id,group_id,teacher_id) references public.group_rate_versions(id,group_id,teacher_id) on delete restrict,
  foreign key(lesson_id,previous_revision) references public.group_settlement_revisions(lesson_id,revision) on delete restrict,
  check((revision=1 and previous_revision is null) or (revision>1 and previous_revision=revision-1))
);
create table public.group_settlement_items (
  id uuid primary key default gen_random_uuid(),
  revision_id uuid not null,
  participant_id uuid not null,
  lesson_id uuid not null,
  teacher_id uuid not null,
  student_id uuid not null,
  attendance_status text not null check(attendance_status in ('present','absent','excused_early','excused_late','paused','withdrawn')),
  charge_kind text not null check(charge_kind in ('tuition','absence_compensation','none')),
  amount_minor bigint not null check(amount_minor between 0 and 100000000000),
  currency public.finance_currency not null,
  reason text check(reason is null or char_length(reason)<=500),
  active_root_id uuid,
  unique(revision_id,participant_id),unique(id,lesson_id,teacher_id,student_id),
  foreign key(revision_id,lesson_id,teacher_id) references public.group_settlement_revisions(id,lesson_id,teacher_id) on delete restrict,
  foreign key(participant_id,lesson_id,teacher_id,student_id) references public.lesson_participants(id,lesson_id,teacher_id,student_id) on delete restrict,
  check((charge_kind='none' and amount_minor=0 and active_root_id is null)
    or(charge_kind='tuition' and attendance_status='present' and amount_minor>0 and active_root_id is not null)
    or(charge_kind='absence_compensation' and attendance_status in ('absent','excused_late') and amount_minor>0
       and nullif(btrim(reason),'') is not null and active_root_id is not null))
);
-- Cyclic relationship intentionally deferred; generate stable root UUID in settle RPC.
alter table public.student_finance_transactions add column group_settlement_item_id uuid,
  add constraint student_finance_group_item_fk foreign key(group_settlement_item_id,lesson_id,teacher_id,student_id)
    references public.group_settlement_items(id,lesson_id,teacher_id,student_id) on delete restrict,
  add constraint student_finance_group_item_shape check(group_settlement_item_id is null or
    (transaction_type='lesson_charge' and lesson_id is not null));
alter table public.student_finance_transactions add unique(id,lesson_id,teacher_id,student_id);
alter table public.group_settlement_items add foreign key(active_root_id,lesson_id,teacher_id,student_id)
 references public.student_finance_transactions(id,lesson_id,teacher_id,student_id) deferrable initially deferred;
drop index public.student_finance_one_lesson_charge_idx;
create unique index student_finance_one_lesson_charge_idx on public.student_finance_transactions(lesson_id)
 where transaction_type='lesson_charge' and group_settlement_item_id is null;
create unique index student_finance_group_charge_item_idx on public.student_finance_transactions(group_settlement_item_id)
 where group_settlement_item_id is not null;

create table public.student_group_finance_references (
  teacher_id uuid not null,
  student_id uuid not null,
  group_id uuid not null,
  primary key(teacher_id,student_id),
  foreign key(teacher_id,student_id) references public.teacher_students(teacher_id,student_id) on delete restrict,
  foreign key(group_id,teacher_id) references public.lesson_groups(id,teacher_id) on delete restrict
);

-- Raw group data = teacher-only. Student read models use a scoped API.
do $$
declare v_table text;
begin
  foreach v_table in array array['lesson_groups','group_memberships','group_rate_versions',
    'lesson_participants','group_settlement_revisions','group_settlement_items','student_group_finance_references'] loop
    execute format('alter table public.%I enable row level security',v_table);
    execute format('revoke all on public.%I from public,anon,authenticated',v_table);
    execute format('grant select on public.%I to authenticated',v_table);
    execute format('grant all on public.%I to service_role',v_table);
    execute format('create policy group_teacher_read on public.%I for select to authenticated using (teacher_id=auth.uid() and public.is_teacher())',v_table);
  end loop;
end $$;
alter table public.group_rate_tiers enable row level security;
revoke all on public.group_rate_tiers from public,anon,authenticated;
grant select on public.group_rate_tiers to authenticated;
grant all on public.group_rate_tiers to service_role;
create policy group_tier_teacher_read on public.group_rate_tiers for select to authenticated using (
 exists(select 1 from public.group_rate_versions r where r.id=rate_version_id and r.teacher_id=auth.uid() and public.is_teacher()));
alter table public.student_lesson_reservations enable row level security;
revoke all on public.student_lesson_reservations from public,anon,authenticated;
grant all on public.student_lesson_reservations to service_role;
-- Existing lesson RLS remains: teacher owns row, individual student owns student_id.
-- Explicit columns preserve private teacher note and group tariff snapshots.
grant select(lesson_kind,group_id,group_currency,group_standard_amount_minor) on public.lessons to authenticated;

create or replace function public.group_immutable_row()
returns trigger language plpgsql set search_path='' as $$
begin raise exception 'GROUP_HISTORY_IMMUTABLE'; end $$;
revoke all on function public.group_immutable_row() from public,anon,authenticated;
create trigger group_settlement_revision_immutable before update or delete on public.group_settlement_revisions
 for each row execute function public.group_immutable_row();
create trigger group_settlement_item_immutable before update or delete on public.group_settlement_items
 for each row execute function public.group_immutable_row();

-- Guard financial attribution at insert, including privileged callers.
create or replace function public.guard_group_charge_attribution()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_kind text; v_item public.group_settlement_items%rowtype;
begin
  if new.transaction_type='lesson_charge' then
    select lesson_kind into v_kind from public.lessons where id=new.lesson_id;
    if v_kind='group' then
      select * into v_item from public.group_settlement_items where id=new.group_settlement_item_id;
      if not found or v_item.active_root_id is distinct from new.id
        or v_item.amount_minor <> -new.amount_minor or v_item.currency<>new.currency then
        raise exception 'GROUP_CHARGE_ATTRIBUTION_REQUIRED';
      end if;
    elsif new.group_settlement_item_id is not null then raise exception 'INVALID_GROUP_CHARGE';
    end if;
  end if;
  return new;
end $$;
revoke all on function public.guard_group_charge_attribution() from public,anon,authenticated;
create trigger group_charge_attribution before insert on public.student_finance_transactions
for each row execute function public.guard_group_charge_attribution();

create or replace function public.sync_student_lesson_reservation()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.lesson_kind='individual' then
   if TG_OP='UPDATE' and old.student_id is distinct from new.student_id then
     delete from public.student_lesson_reservations where lesson_id=new.id and student_id=old.student_id;
   end if;
   if new.status='cancelled' then
     delete from public.student_lesson_reservations where lesson_id=new.id;
   else
     insert into public.student_lesson_reservations(lesson_id,student_id,starts_at,ends_at)
     values(new.id,new.student_id,new.starts_at,new.ends_at)
     on conflict(lesson_id,student_id) do update set starts_at=excluded.starts_at,ends_at=excluded.ends_at;
   end if;
 else
   if new.status='cancelled' then delete from public.student_lesson_reservations where lesson_id=new.id;
   else
     -- For a future move, resolve the roster for the *new* local date before
     -- inserting reservations. Otherwise an exited member could veto the move.
     if TG_OP='UPDATE' and old.starts_at is distinct from new.starts_at
         and new.status='scheduled' and new.starts_at>now() then
       delete from public.student_lesson_reservations where lesson_id=new.id;
       perform public.group_refresh_roster(new.id);
     end if;
     -- Update only active participants; historical or withdrawn participants do not hold a slot.
     insert into public.student_lesson_reservations(lesson_id,student_id,starts_at,ends_at)
     select new.id,p.student_id,new.starts_at,new.ends_at from public.lesson_participants p
       where p.lesson_id=new.id and p.attendance_status in ('expected','present')
     on conflict(lesson_id,student_id) do update set starts_at=excluded.starts_at,ends_at=excluded.ends_at;
   end if;
 end if;
 return new;
end $$;
revoke all on function public.sync_student_lesson_reservation() from public,anon,authenticated;
create trigger zz_student_lesson_reservation after insert or update of starts_at,ends_at,status,student_id on public.lessons
 for each row execute function public.sync_student_lesson_reservation();

create or replace function public.sync_group_participant_reservation()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_lesson public.lessons%rowtype;
begin
 select * into strict v_lesson from public.lessons where id=new.lesson_id;
 if new.attendance_status in ('expected','present') and v_lesson.status<>'cancelled' then
   insert into public.student_lesson_reservations(lesson_id,student_id,starts_at,ends_at)
   values(new.lesson_id,new.student_id,v_lesson.starts_at,v_lesson.ends_at)
   on conflict(lesson_id,student_id) do update set starts_at=excluded.starts_at,ends_at=excluded.ends_at;
 else
   delete from public.student_lesson_reservations where lesson_id=new.lesson_id and student_id=new.student_id;
 end if;
 return new;
end $$;
revoke all on function public.sync_group_participant_reservation() from public,anon,authenticated;
create trigger zz_group_participant_reservation after insert or update of attendance_status on public.lesson_participants
for each row execute function public.sync_group_participant_reservation();

create or replace function public.guard_lesson_kind()
returns trigger language plpgsql security definer set search_path='' as $$
begin
 if TG_OP='UPDATE' and (new.lesson_kind<>old.lesson_kind or new.group_id is distinct from old.group_id) then
  raise exception 'LESSON_KIND_IMMUTABLE';
 end if;
 if TG_OP='UPDATE' and old.lesson_kind='group' and new.status is distinct from old.status
    and new.group_revision<>old.group_revision+1 then
   raise exception 'GROUP_LESSON_REQUIRES_SETTLEMENT';
 end if;
 if new.recurring_lesson_id is not null and exists(select 1 from public.recurring_lessons r
  where r.id=new.recurring_lesson_id and r.lesson_kind<>new.lesson_kind) then raise exception 'LESSON_SERIES_KIND_MISMATCH'; end if;
 return new;
end $$;
revoke all on function public.guard_lesson_kind() from public,anon,authenticated;
create trigger guard_lesson_kind before insert or update of lesson_kind,group_id,recurring_lesson_id,status on public.lessons
 for each row execute function public.guard_lesson_kind();
alter type public.notification_type add value if not exists 'group_lesson_event';
commit;
