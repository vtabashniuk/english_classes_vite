import test from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';

const load = (prefix) => {
  const dir = new URL('../supabase/migrations/', import.meta.url);
  const name = readdirSync(dir).find((file) => file.startsWith(prefix));
  assert.ok(name, `Missing migration ${prefix}`);
  return readFileSync(new URL(name, dir), 'utf8').toLowerCase();
};
const foundation = load('20261227230000');
const scheduling = load('20261227231000');
const settlement = load('20261227232000');
const integration = load('20261227233000');
const finance = load('20261227234000');

test('group foundation is additive and has one parent lesson with constrained participants', () => {
  assert.match(foundation, /add column lesson_kind text not null default 'individual'/);
  assert.match(foundation, /lesson_kind='group' and student_id is null and group_id is not null/);
  assert.match(foundation, /unique\(lesson_id,student_id\)/);
  assert.match(foundation, /foreign key\(membership_id,group_id,teacher_id,student_id\)/);
});
test('participant and individual reservations share a database exclusion guard', () => {
  assert.match(foundation, /exclude using gist\(student_id with =,tstzrange\(starts_at,ends_at,'\[\)'\) with &&\)/);
  assert.match(foundation, /sync_student_lesson_reservation/);
  assert.match(foundation, /sync_group_participant_reservation/);
  assert.match(scheduling, /exception when exclusion_violation then raise exception 'lesson_time_conflict'/);
});
test('group pricing and dated membership are independent of individual tariff', () => {
  assert.match(foundation, /create table public.group_rate_versions/);
  assert.match(foundation, /primary key\(rate_version_id,present_count\)/);
  assert.match(scheduling, /l\.pricing_date>=p_effective_from/);
  assert.match(scheduling, /l\.status='scheduled' and l\.starts_at>now\(\)/);
  assert.match(scheduling, /reschedule_price_policy='target_date_tariff'/);
});
test('settlement uses immutable revisions, idempotency, optimistic version and server amounts', () => {
  assert.match(foundation, /unique\(lesson_id,request_key\)/);
  assert.match(foundation, /group_settlement_revision_immutable/);
  assert.match(settlement, /group_idempotency_key_reused/);
  assert.match(settlement, /group_settlement_stale/);
  assert.match(settlement, /group_tiers_snapshot->>v_n::text/);
  assert.match(settlement, /group_correction_reason_required/);
});
test('group charges extend ledger without rewriting individual root uniqueness or fabricating payments', () => {
  assert.match(foundation, /where transaction_type='lesson_charge' and group_settlement_item_id is null/);
  assert.match(foundation, /student_finance_group_charge_item_idx/);
  assert.match(settlement, /'reversal',v_old.amount_minor/);
  assert.match(settlement, /'lesson_charge',-v_item.amount_minor/);
  assert.doesNotMatch(settlement, /insert into public\.(payments|student_payments)\b/);
  assert.doesNotMatch(settlement, /(?:update|delete from) public\.student_finance_transactions\b/);
});
test('group functions scoped, private helpers, student DTO restricted and legacy mutations guarded', () => {
  assert.match(scheduling, /teacher_id=p_teacher_id and l.lesson_kind='group'/);
  assert.match(scheduling, /where p.student_id=auth.uid\(\)/);
  assert.match(scheduling, /group_calculate_settlement|group_require_lesson/);
  assert.match(foundation, /create policy group_teacher_read.*teacher_id=auth.uid/);
  assert.match(integration, /group_lesson_requires_group_rpc/);
  assert.match(settlement, /revoke all on function public.group_calculate_settlement/);
});
test('group recurrence reuses materialization, automation does not mark groups missed', () => {
  assert.match(integration, /if v_rule.lesson_kind='group' then/);
  assert.match(integration, /group_insert_occurrence\(v_rule.group_id/);
  assert.match(integration, /where l.lesson_kind='individual' and l.status = 'scheduled'/);
  assert.match(integration, /group_lesson_event.*outcomerequired/);
  assert.match(integration, /sync_group_learning_lifecycle/);
});
test('reference source and estimate coverage integrate with existing financial read model', () => {
  assert.match(finance, /create or replace view public.teacher_student_finance_health/);
  assert.match(finance, /student_group_finance_references/);
  assert.match(finance, /group_standard_amount_minor/);
  assert.match(finance, /get_group_aware_finance_summary/);
  assert.match(finance, /reconcile_student_financial_access/);
});
