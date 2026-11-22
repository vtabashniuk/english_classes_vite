-- Gate S0.6.4: link student-visible instructions to teacher receiving accounts.
-- Deploy with coordinated S0.6.4 API/UI. The old client is incompatible.
-- Does NOT mutate payments, finance transactions, or tax accruals.
begin;

-- Existing primary key prevents multiple instructions per currency.
-- Keep legacy rows (including their full bank details) without guessing which
-- of several same-currency teacher accounts they belong to.
alter table public.teacher_payment_instructions
  add column id uuid not null default gen_random_uuid(),
  add column payment_account_id uuid,
  add column legacy_was_published boolean not null default false,
  add column display_name text not null default '';

update public.teacher_payment_instructions
set legacy_was_published = is_published,
    is_published = false
where payment_account_id is null;

alter table public.teacher_payment_instructions
  drop constraint teacher_payment_instructions_pkey;

alter table public.teacher_payment_instructions
  add constraint teacher_payment_instructions_pkey primary key (id),
  add constraint teacher_payment_instructions_account_teacher_currency_fk
    foreign key (payment_account_id, teacher_id, currency)
    references public.payment_accounts (id, teacher_id, currency)
    on update restrict on delete restrict,
  add constraint teacher_payment_instructions_one_per_account
    unique (payment_account_id);

-- Only one unlinked legacy draft per teacher/currency. Linked instructions
-- are unrestricted in number per currency (one per account).
create unique index teacher_payment_instructions_legacy_unique_idx
  on public.teacher_payment_instructions (teacher_id, currency)
  where payment_account_id is null;

alter table public.teacher_payment_instructions
  add constraint teacher_payment_instructions_display_name_length
  check (char_length(display_name) <= 100);

create index teacher_payment_instructions_public_lookup_idx
  on public.teacher_payment_instructions (teacher_id, currency, is_published)
  where payment_account_id is not null;

-- SECURITY DEFINER is deliberate: students do not have SELECT access to
-- payment_accounts (their teacher's internal account registry).
-- Only a boolean is exposed, never account details.
create or replace function public.is_publishable_payment_account(
  p_account_id uuid,
  p_teacher_id uuid,
  p_currency public.finance_currency
)
returns boolean
language sql
stable
security definer
set search_path = ''
as $function$
  select exists (
    select 1
    from public.payment_accounts a
    where a.id = p_account_id
      and a.teacher_id = p_teacher_id
      and a.currency = p_currency
      and a.is_active = true
      and a.owner_type = 'pe'::public.payment_account_owner_type
      and a.account_type = 'bank_account'::public.payment_account_type
  );
$function$;

revoke all on function public.is_publishable_payment_account(
  uuid, uuid, public.finance_currency
) from public, anon;
grant execute on function public.is_publishable_payment_account(
  uuid, uuid, public.finance_currency
) to authenticated, service_role;

-- Teachers cannot publish unlinked drafts or personal/cash/inactive accounts.
create or replace function public.validate_teacher_payment_instruction_publish()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if new.is_published and not public.is_publishable_payment_account(
    new.payment_account_id, new.teacher_id, new.currency
  ) then
    raise exception 'PAYMENT_INSTRUCTION_ACCOUNT_NOT_PUBLISHABLE'
      using errcode = '23514';
  end if;
  return new;
end;
$function$;

create trigger validate_teacher_payment_instruction_publish_trg
  before insert or update of is_published, payment_account_id, teacher_id, currency
  on public.teacher_payment_instructions
  for each row execute function public.validate_teacher_payment_instruction_publish();

-- Student visibility requires BOTH explicit publication and the live,
-- eligible account. Archiving an account immediately hides its instructions.
drop policy "Active student reads published payment instructions"
  on public.teacher_payment_instructions;
create policy "Active student reads published payment instructions"
on public.teacher_payment_instructions for select to authenticated
using (
  is_published
  and public.is_publishable_payment_account(payment_account_id, teacher_id, currency)
  and exists (
    select 1 from public.profiles student
    where student.id = (select auth.uid())
      and student.role = 'student'
      and student.is_active = true
  )
  and exists (
    select 1 from public.teacher_students rel
    where rel.teacher_id = teacher_payment_instructions.teacher_id
      and rel.student_id = (select auth.uid())
      and rel.is_active = true
  )
);

comment on table public.teacher_payment_instructions is
  'Per-account teacher payment instructions. Multiple published accounts per currency are supported; student visibility requires an active linked PE bank account.';
comment on column public.teacher_payment_instructions.legacy_was_published is
  'Migration audit flag: row was published in the old per-currency model. Legacy rows are hidden until the teacher explicitly links and republishes them.';
comment on column public.teacher_payment_instructions.payment_account_id is
  'Nullable only for unlinked legacy drafts; published instructions must refer to an active PE bank account owned by the teacher.';


-- Generic bank provider allows any financial institution; do not mislabel as Monobank.
create or replace function public.create_payment_account(
  p_name text,
  p_provider text,
  p_account_type public.payment_account_type,
  p_currency public.finance_currency,
  p_external_ref text default null,
  p_owner_type public.payment_account_owner_type default 'personal'::public.payment_account_owner_type
)
returns public.payment_accounts
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_teacher_id uuid;
  v_name text;
  v_provider text;
  v_external_ref text;
  v_result public.payment_accounts%rowtype;
begin
  v_teacher_id := auth.uid();

  if v_teacher_id is null then
    raise exception 'AUTH_REQUIRED';
  end if;

  if not public.is_teacher() then
    raise exception 'TEACHER_REQUIRED';
  end if;

  v_name := trim(p_name);
  v_provider := lower(trim(p_provider));
  v_external_ref := nullif(trim(p_external_ref), '');

  if v_name is null or char_length(v_name) not between 1 and 100 then
    raise exception 'INVALID_PAYMENT_ACCOUNT_NAME';
  end if;

  if v_provider is null or char_length(v_provider) not between 1 and 50 then
    raise exception 'INVALID_PAYMENT_ACCOUNT_PROVIDER';
  end if;

  if v_provider not in ('manual', 'monobank', 'bank') then
    raise exception 'UNSUPPORTED_PAYMENT_ACCOUNT_PROVIDER';
  end if;

  if p_owner_type = 'personal'::public.payment_account_owner_type
     and p_account_type not in (
       'card'::public.payment_account_type,
       'cash'::public.payment_account_type
     ) then
    raise exception 'PERSONAL_ACCOUNT_TYPE_NOT_ALLOWED';
  end if;

  if p_owner_type = 'pe'::public.payment_account_owner_type
     and not exists (
       select 1
       from public.teacher_tax_profiles p
       where p.teacher_id = v_teacher_id
         and p.taxpayer_type = 'pe'::public.teacher_taxpayer_type
         and p.effective_from <= public.get_teacher_local_date(v_teacher_id)
         and (p.effective_to is null or public.get_teacher_local_date(v_teacher_id) < p.effective_to)
     ) then
    raise exception 'PE_TAX_PROFILE_REQUIRED_FOR_ACCOUNT';
  end if;

  if p_account_type = 'cash'::public.payment_account_type and v_provider <> 'manual' then
    raise exception 'CASH_ACCOUNT_REQUIRES_MANUAL_PROVIDER';
  end if;

  if p_account_type <> 'cash'::public.payment_account_type and v_provider = 'manual' then
    raise exception 'NON_CASH_ACCOUNT_REQUIRES_BANK_PROVIDER';
  end if;

  insert into public.payment_accounts (
    teacher_id,
    name,
    provider,
    account_type,
    currency,
    external_ref,
    owner_type
  )
  values (
    v_teacher_id,
    v_name,
    v_provider,
    p_account_type,
    p_currency,
    v_external_ref,
    p_owner_type
  )
  returning * into v_result;

  return v_result;
end;
$function$;

-- Account metadata changes are intentionally RPC-only: no direct UPDATE grants.
-- Ownership/type/currency/provider cannot be changed by this RPC. Existing
-- financial classification and tax accruals remain immutable.
create or replace function public.manage_my_payment_account(
  p_account_id uuid,
  p_name text,
  p_is_active boolean
)
returns public.payment_accounts
language plpgsql
security definer
set search_path = ''
as $function$
declare
  v_result public.payment_accounts%rowtype;
begin
  if auth.uid() is null or not public.is_teacher() then
    raise exception 'TEACHER_REQUIRED' using errcode = '42501';
  end if;
  if p_name is null or char_length(trim(p_name)) not between 1 and 100
     or p_is_active is null then
    raise exception 'INVALID_PAYMENT_ACCOUNT_UPDATE' using errcode = '22023';
  end if;

  update public.payment_accounts
     set name = trim(p_name), is_active = p_is_active, updated_at = now()
   where id = p_account_id and teacher_id = auth.uid()
   returning * into v_result;
  if not found then
    raise exception 'PAYMENT_ACCOUNT_NOT_FOUND' using errcode = 'P0002';
  end if;
  return v_result;
end;
$function$;
revoke all on function public.manage_my_payment_account(uuid, text, boolean) from public, anon;
grant execute on function public.manage_my_payment_account(uuid, text, boolean)
  to authenticated, service_role;

-- Classification RPC from earlier releases must not silently reclassify a
-- public account while an instruction is linked (even when no payments exist).
-- Explicitly lock the public-instruction ownership link.
create or replace function public.prevent_payment_account_public_reclassification()
returns trigger
language plpgsql
security definer
set search_path = ''
as $function$
begin
  if (new.owner_type, new.account_type, new.currency, new.teacher_id)
      is distinct from (old.owner_type, old.account_type, old.currency, old.teacher_id)
     and exists (
       select 1 from public.teacher_payment_instructions i
       where i.payment_account_id = old.id
     ) then
    raise exception 'PAYMENT_ACCOUNT_PUBLIC_CLASSIFICATION_LOCKED'
      using errcode = '23514';
  end if;
  return new;
end;
$function$;
create trigger prevent_payment_account_public_reclassification_trg
before update on public.payment_accounts
for each row execute function public.prevent_payment_account_public_reclassification();

commit;
