-- D07: use a reference tariff only for policy thresholds and coverage.
-- Actual group charges continue to use immutable group snapshots.
begin;
create or replace view public.teacher_student_finance_health
with (security_invoker = true)
as
with recursive
relationships as (
  select
    ts.teacher_id,
    ts.student_id,
    p.full_name as student_name,
    p.email as student_email,
    bs.billing_currency
  from public.teacher_students ts
  join public.profiles p
    on p.id = ts.student_id
  left join public.student_billing_settings bs
    on bs.teacher_id = ts.teacher_id
   and bs.student_id = ts.student_id
  where ts.is_active = true
),
individual_rate as (
  select distinct on (r.teacher_id, r.student_id)
    r.teacher_id,
    r.student_id,
    r.amount_minor,
    r.currency
  from public.student_lesson_rates r
  where r.effective_from <= public.get_teacher_local_date(r.teacher_id)
    and (
      r.effective_to is null
      or public.get_teacher_local_date(r.teacher_id) < r.effective_to
    )
  order by r.teacher_id, r.student_id, r.effective_from desc
),
group_candidates as (
 select m.teacher_id,m.student_id,m.group_id,r.standard_amount_per_person_minor as amount_minor,r.currency
 from public.group_memberships m
 join public.lesson_groups g on g.id=m.group_id and not g.is_archived
 left join public.group_rate_versions r on r.group_id=m.group_id
   and r.effective_from<=public.get_teacher_local_date(m.teacher_id)
   and (r.effective_to is null or public.get_teacher_local_date(m.teacher_id)<r.effective_to)
 where m.effective_from<=public.get_teacher_local_date(m.teacher_id)
 and (m.effective_to is null or public.get_teacher_local_date(m.teacher_id)<m.effective_to)
), group_count as (
 select teacher_id,student_id,count(*) as candidate_count from group_candidates group by teacher_id,student_id
), active_rate as (
 select rel.teacher_id,rel.student_id,
 case when choice.group_id is not null or ir.amount_minor is null then gc.amount_minor else ir.amount_minor end as amount_minor,
 case when choice.group_id is not null or ir.amount_minor is null then gc.currency else ir.currency end as currency,
 case when choice.group_id is not null or ir.amount_minor is null then 'group'::text else 'individual'::text end as reference_kind,
 coalesce(choice.group_id,gc.group_id) as reference_group_id
 from relationships rel
 left join individual_rate ir on ir.teacher_id=rel.teacher_id and ir.student_id=rel.student_id
 left join public.student_group_finance_references choice on choice.teacher_id=rel.teacher_id and choice.student_id=rel.student_id
 left join group_count cnt on cnt.teacher_id=rel.teacher_id and cnt.student_id=rel.student_id
 left join group_candidates gc on gc.teacher_id=rel.teacher_id and gc.student_id=rel.student_id
  and (gc.group_id=choice.group_id or (choice.group_id is null and ir.amount_minor is null and cnt.candidate_count=1))
), balance_base as (
  select
    rel.teacher_id,rel.student_id,rel.student_name,rel.student_email,
    coalesce(case when ar.reference_kind='group' then ar.currency end,rel.billing_currency) as billing_currency,
    coalesce(b.balance_minor, 0)::bigint as balance_minor,
    greatest(-coalesce(b.balance_minor, 0), 0)::bigint as debt_minor
  from relationships rel
  left join active_rate ar on ar.teacher_id=rel.teacher_id and ar.student_id=rel.student_id
  left join public.student_finance_balances b
    on b.teacher_id = rel.teacher_id
   and b.student_id = rel.student_id
   and b.currency = coalesce(case when ar.reference_kind='group' then ar.currency end,rel.billing_currency)
),
coverage_balance_rows as (
  select
    rel.teacher_id,
    rel.student_id,
    ar.currency as coverage_currency,
    b.currency as source_currency,
    b.balance_minor as source_balance_minor,
    public.finance_coverage_convert_balance_minor(
      b.balance_minor,
      b.currency,
      ar.currency,
      public.get_teacher_local_date(rel.teacher_id)
    ) as converted_balance_minor
  from relationships rel
  join active_rate ar
    on ar.teacher_id = rel.teacher_id
   and ar.student_id = rel.student_id
  join public.student_finance_balances b
    on b.teacher_id = rel.teacher_id
   and b.student_id = rel.student_id
  where b.balance_minor <> 0 and ar.currency is not null
),
coverage_balances as (
  select
    r.teacher_id,
    r.student_id,
    r.coverage_currency,
    coalesce(sum(coalesce(r.converted_balance_minor, 0)), 0)::bigint
      as coverage_balance_minor,
    bool_or(r.source_currency <> r.coverage_currency) as coverage_uses_fx,
    count(*) filter (
      where r.source_currency <> r.coverage_currency
        and r.converted_balance_minor is null
    )::integer as missing_fx_balance_count
  from coverage_balance_rows r
  group by r.teacher_id, r.student_id, r.coverage_currency
),
lesson_charge_chain as (
  select
    t.id as root_charge_id,
    t.id as node_id,
    t.teacher_id,
    t.student_id,
    t.currency,
    t.effective_at as root_effective_at,
    t.created_at as root_created_at,
    abs(t.amount_minor)::bigint as root_charge_minor,
    0::integer as depth
  from public.student_finance_transactions t
  where t.transaction_type = 'lesson_charge'::public.finance_transaction_type

  union all

  select
    c.root_charge_id,
    r.id,
    c.teacher_id,
    c.student_id,
    c.currency,
    c.root_effective_at,
    c.root_created_at,
    c.root_charge_minor,
    c.depth + 1
  from lesson_charge_chain c
  join public.student_finance_transactions r
    on r.reversal_of_id = c.node_id
   and r.transaction_type = 'reversal'::public.finance_transaction_type
),
lesson_charge_heads as (
  select distinct on (c.root_charge_id)
    c.root_charge_id,
    c.teacher_id,
    c.student_id,
    c.currency,
    c.root_effective_at,
    c.root_created_at,
    c.root_charge_minor,
    c.depth
  from lesson_charge_chain c
  order by c.root_charge_id, c.depth desc
),
active_lesson_charges as (
  select
    h.teacher_id,
    h.student_id,
    h.currency,
    h.root_charge_id as id,
    h.root_charge_minor as charge_minor,
    h.root_effective_at as effective_at,
    h.root_created_at as created_at
  from lesson_charge_heads h
  where mod(h.depth, 2) = 0
),
ranked_lesson_charges as (
  select
    c.*,
    sum(c.charge_minor) over (
      partition by c.teacher_id, c.student_id, c.currency
      order by c.effective_at desc, c.created_at desc, c.id desc
      rows between unbounded preceding and current row
    )::bigint as cumulative_charge_minor
  from active_lesson_charges c
),
unpaid_lessons as (
  select
    b.teacher_id,
    b.student_id,
    count(c.id) filter (
      where b.debt_minor > 0
        and (c.cumulative_charge_minor - c.charge_minor) < b.debt_minor
    )::integer as unpaid_lesson_count
  from balance_base b
  left join ranked_lesson_charges c
    on c.teacher_id = b.teacher_id
   and c.student_id = b.student_id
   and c.currency = b.billing_currency
  group by b.teacher_id, b.student_id
),
upcoming_priced_rows as (
  select
    l.teacher_id,
    l.student_id,
    l.id,
    l.starts_at,
    l.price_currency,
    l.price_amount_minor,
    ar.currency as coverage_currency,
    public.finance_coverage_convert_cost_minor(
      l.price_amount_minor,
      l.price_currency,
      ar.currency,
      public.get_teacher_local_date(l.teacher_id)
    ) as coverage_price_minor
  from public.lessons l
  join active_rate ar
    on ar.teacher_id = l.teacher_id
   and ar.student_id = l.student_id
  where l.status = 'scheduled'::public.lesson_status
    and ar.currency is not null
    and l.starts_at >= now()
    and l.price_amount_minor is not null
    and l.price_currency is not null
  union all
  select l.teacher_id,p.student_id,l.id,l.starts_at,l.group_currency,l.group_standard_amount_minor,ar.currency,
    public.finance_coverage_convert_cost_minor(l.group_standard_amount_minor,l.group_currency,ar.currency,public.get_teacher_local_date(l.teacher_id))
  from public.lessons l join public.lesson_participants p on p.lesson_id=l.id
  join active_rate ar on ar.teacher_id=l.teacher_id and ar.student_id=p.student_id
  where l.lesson_kind='group' and l.status='scheduled' and l.starts_at>=now() and p.attendance_status='expected' and ar.currency is not null
), upcoming_priced as (
  select
    u.*,
    sum(coalesce(u.coverage_price_minor, 0)) over (
      partition by u.teacher_id, u.student_id
      order by u.starts_at asc, u.id asc
      rows between unbounded preceding and current row
    )::bigint as cumulative_price_minor,
    sum(case when u.coverage_price_minor is null then 1 else 0 end) over (
      partition by u.teacher_id, u.student_id
      order by u.starts_at asc, u.id asc
      rows between unbounded preceding and current row
    )::integer as cumulative_missing_fx
  from upcoming_priced_rows u
),
coverage as (
  select
    rel.teacher_id,
    rel.student_id,
    count(u.id) filter (
      where coalesce(cb.coverage_balance_minor, 0) > 0
        and u.cumulative_missing_fx = 0
        and u.cumulative_price_minor <= coalesce(cb.coverage_balance_minor, 0)
    )::integer as covered_scheduled_lessons,
    count(u.id)::integer as priced_upcoming_lessons,
    coalesce(sum(u.coverage_price_minor), 0)::bigint as scheduled_total_minor,
    count(u.id) filter (
      where u.coverage_price_minor is null
    )::integer as missing_fx_lesson_count
  from relationships rel
  left join coverage_balances cb
    on cb.teacher_id = rel.teacher_id
   and cb.student_id = rel.student_id
  left join upcoming_priced u
    on u.teacher_id = rel.teacher_id
   and u.student_id = rel.student_id
  group by rel.teacher_id, rel.student_id, cb.coverage_balance_minor
)
select
  b.teacher_id,
  b.student_id,
  b.student_name,
  b.student_email,
  b.billing_currency,
  b.balance_minor,
  b.debt_minor,
  coalesce(u.unpaid_lesson_count, 0)::integer as unpaid_lesson_count,
  ar.amount_minor as current_rate_minor,
  ar.currency as current_rate_currency,
  coalesce(c.covered_scheduled_lessons, 0)::integer as covered_scheduled_lessons,
  coalesce(c.priced_upcoming_lessons, 0)::integer as priced_upcoming_lessons,
  case
    when ar.amount_minor is null or ar.amount_minor <= 0 then null
    when (
      coalesce(cb.missing_fx_balance_count, 0) > 0
      or coalesce(c.missing_fx_lesson_count, 0) > 0
    ) then null
    when coalesce(cb.coverage_balance_minor, 0) <= 0 then 0
    when coalesce(c.priced_upcoming_lessons, 0) > 0
      and coalesce(c.covered_scheduled_lessons, 0) < coalesce(c.priced_upcoming_lessons, 0)
      then coalesce(c.covered_scheduled_lessons, 0)
    else
      coalesce(c.priced_upcoming_lessons, 0)
      + floor(
          greatest(
            coalesce(cb.coverage_balance_minor, 0)
              - coalesce(c.scheduled_total_minor, 0),
            0
          )::numeric / ar.amount_minor::numeric
        )::integer
  end as remaining_lesson_count,
  -- New columns are appended after the original view shape so CREATE OR
  -- REPLACE VIEW remains backward-compatible with existing dependencies.
  ar.currency as coverage_currency,
  coalesce(cb.coverage_balance_minor, 0)::bigint as coverage_balance_minor,
  coalesce(cb.coverage_uses_fx, false) as coverage_uses_fx,
  (
    coalesce(cb.missing_fx_balance_count, 0) > 0
    or coalesce(c.missing_fx_lesson_count, 0) > 0
  ) as coverage_fx_pending,
  case when ar.amount_minor is not null then ar.reference_kind end as reference_kind,
  case when ar.reference_kind='group' then ar.reference_group_id end as reference_group_id,
  (ar.amount_minor is null) as reference_missing,
  exists(select 1 from public.student_finance_balances bb where bb.teacher_id=b.teacher_id and bb.student_id=b.student_id and bb.balance_minor<0) as has_currency_debt
from balance_base b
left join unpaid_lessons u
  on u.teacher_id = b.teacher_id
 and u.student_id = b.student_id
left join active_rate ar
  on ar.teacher_id = b.teacher_id
 and ar.student_id = b.student_id
left join coverage_balances cb
  on cb.teacher_id = b.teacher_id
 and cb.student_id = b.student_id
left join coverage c
  on c.teacher_id = b.teacher_id
 and c.student_id = b.student_id;


comment on view public.teacher_student_finance_health is
 'Individual or group reference tariff for coverage and financial-access thresholds; projected group prices are standard per-person estimates. Raw balances remain currency-specific.';
-- Explicit choice is independent of group tariff and does not mutate pricing.
create or replace function public.set_student_group_finance_reference(p_student_id uuid,p_group_id uuid default null)
returns void language plpgsql security definer set search_path='' as $$
declare v_teacher uuid:=public.group_assert_teacher();v_today date;
begin
 v_today:=public.get_teacher_local_date(v_teacher);
 if not exists(select 1 from public.teacher_students r join public.profiles p on p.id=r.student_id
   where r.teacher_id=v_teacher and r.student_id=p_student_id and r.is_active and p.is_active
    and r.learning_status<>'inactive') then raise exception 'STUDENT_NOT_FOUND'; end if;
 if p_group_id is null then
  delete from public.student_group_finance_references where teacher_id=v_teacher and student_id=p_student_id;
 else
  perform public.group_require_owned(p_group_id,v_teacher,true);
  if not exists(select 1 from public.group_memberships m where m.group_id=p_group_id and m.student_id=p_student_id
   and m.effective_from<=v_today and (m.effective_to is null or v_today<m.effective_to))
   then raise exception 'GROUP_REFERENCE_NOT_ELIGIBLE'; end if;
  if not exists(select 1 from public.group_rate_snapshot(p_group_id,v_today)) then raise exception 'GROUP_RATE_NOT_FOUND'; end if;
  insert into public.student_group_finance_references(teacher_id,student_id,group_id)
  values(v_teacher,p_student_id,p_group_id) on conflict(teacher_id,student_id) do update set group_id=excluded.group_id;
 end if;
 perform public.reconcile_student_financial_access(v_teacher,p_student_id,false,null);
end $$;

create or replace function public.get_group_aware_finance_summary(p_student_id uuid)
returns jsonb language plpgsql stable security definer set search_path='' as $$
declare v_user uuid:=auth.uid();v_teacher uuid;v_h record;v_balances jsonb;
begin
 if v_user is null then raise exception 'AUTH_REQUIRED'; end if;
 if public.is_teacher() then
  v_teacher:=v_user;
  if not public.is_my_student(p_student_id) then raise exception 'STUDENT_NOT_FOUND'; end if;
 elsif v_user=p_student_id and exists(select 1 from public.profiles p where p.id=v_user and p.role='student' and p.is_active) then
  select teacher_id into v_teacher from public.teacher_students where student_id=v_user and is_active;
  if not found then raise exception 'STUDENT_NOT_FOUND'; end if;
 else raise exception 'FORBIDDEN'; end if;
 select * into v_h from public.teacher_student_finance_health where teacher_id=v_teacher and student_id=p_student_id;
 select coalesce(jsonb_agg(jsonb_build_object('currency',b.currency,'balanceMinor',b.balance_minor) order by b.currency),'[]')
 into v_balances from public.student_finance_balances b where b.teacher_id=v_teacher and b.student_id=p_student_id;
 return jsonb_build_object('referenceKind',v_h.reference_kind,'referenceGroupId',v_h.reference_group_id,
  'referenceMissing',coalesce(v_h.reference_missing,true),'referenceAmountMinor',v_h.current_rate_minor,
  'referenceCurrency',v_h.current_rate_currency,'coverageBalanceMinor',v_h.coverage_balance_minor,
  'coverageFxPending',v_h.coverage_fx_pending,'estimatedCoveredLessons',v_h.covered_scheduled_lessons,
  'estimatedRemainingLessons',v_h.remaining_lesson_count,'hasCurrencyDebt',coalesce(v_h.has_currency_debt,false),'balances',v_balances);
end $$;

-- Reconcile active subjects when a dated reference or source changes. Every
-- financial access read already reconciles using the current local date.
create or replace function public.group_reference_changed()
returns trigger language plpgsql security definer set search_path='' as $$
declare v_m record; v_group_id uuid;
begin
 if TG_TABLE_NAME='lesson_groups' then v_group_id:=new.id; else v_group_id:=new.group_id; end if;
 for v_m in select distinct m.teacher_id,m.student_id from public.group_memberships m
 join public.teacher_students r on r.teacher_id=m.teacher_id and r.student_id=m.student_id
 where m.group_id=v_group_id and r.is_active
 order by m.teacher_id,m.student_id loop
  perform public.reconcile_student_financial_access(v_m.teacher_id,v_m.student_id,false,null);
 end loop;
 return new;
end $$;
revoke all on function public.group_reference_changed() from public,anon,authenticated;
create trigger group_reference_archive after update of is_archived on public.lesson_groups
 for each row when(old.is_archived is distinct from new.is_archived) execute function public.group_reference_changed();
-- Membership and rate RPCs re-evaluate via a deferred trigger, after all related
-- rows are present. Future effective dates are resolved at access-read time.
create constraint trigger group_reference_membership after insert or update on public.group_memberships
 deferrable initially deferred for each row execute function public.group_reference_changed();
create constraint trigger group_reference_rate after insert or update on public.group_rate_versions
 deferrable initially deferred for each row execute function public.group_reference_changed();

revoke all on function public.set_student_group_finance_reference(uuid,uuid),
 public.get_group_aware_finance_summary(uuid) from public,anon,authenticated;
grant execute on function public.set_student_group_finance_reference(uuid,uuid),
 public.get_group_aware_finance_summary(uuid) to authenticated;
commit;

notify pgrst, 'reload schema';
