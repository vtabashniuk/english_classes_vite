import assert from "node:assert/strict";
import test from "node:test";
import { readFileSync } from "node:fs";
import { buildMembershipEndPayload, canCorrectMembershipEnd, getMembershipRate } from "../src/features/groups/lib/groupForms.js";
import { getGroupErrorKey } from "../src/features/groups/lib/groupErrors.js";

const today = "2026-12-31";
const draft = { membershipId: "member-a", membershipFrom: "2026-12-20", membershipTo: "2027-01-07", effectiveFrom: "2027-05-07", cancelEnd: false };
const source = (file) => readFileSync(new URL(`../${file}`, import.meta.url), "utf8");

test("extend or shorten pending termination using membership identity and optimistic date", () => {
  assert.deepEqual(buildMembershipEndPayload(draft, today), { value: {
    membershipId: "member-a", expectedEffectiveTo: "2027-01-07", effectiveTo: "2027-05-07",
  } });
  assert.equal(buildMembershipEndPayload({ ...draft, effectiveFrom: "2027-01-03" }, today).value.effectiveTo, "2027-01-03");
});
test("cancel pending termination without inserting a new membership", () => {
  assert.deepEqual(buildMembershipEndPayload({ ...draft, cancelEnd: true }, today).value,
    { membershipId: "member-a", expectedEffectiveTo: "2027-01-07", effectiveTo: null });
});
test("cannot correct effective/past ends, open memberships, or cancelled zero-length ranges", () => {
  for (const end of [today, "2026-12-30", null]) {
    assert.equal(canCorrectMembershipEnd({ effective_from: "2026-12-20", effective_to: end }, today), false);
    assert.equal(buildMembershipEndPayload({ ...draft, membershipTo: end }, today).error, "endNotEditable");
  }
  assert.equal(canCorrectMembershipEnd({ effective_from: "2027-01-10", effective_to: "2027-01-10" }, today), false);
});
test("reject invalid new dates and dates before membership starts", () => {
  for (const effectiveFrom of ["2026-12-30", "2027-02-30", ""]) {
    assert.equal(buildMembershipEndPayload({ ...draft, effectiveFrom }, today).error, "datePast");
  }
  assert.equal(buildMembershipEndPayload({ ...draft, membershipFrom: "2027-01-02", effectiveFrom: today }, today).error, "datePast");
});
test("group rate selection distinguishes group, date, archived and ended membership", () => {
  const group = { id: "g1", is_archived: false };
  const membership = { group_id: "g1", effective_from: "2026-12-20", effective_to: null };
  const rates = [
    { group_id: "g2", effective_from: "2026-12-01", effective_to: null, standard_amount_per_person_minor: 500 },
    { group_id: "g1", effective_from: "2027-01-03", effective_to: null, standard_amount_per_person_minor: 1200 },
    { group_id: "g1", effective_from: "2026-12-01", effective_to: "2027-01-03", standard_amount_per_person_minor: 900 },
  ];
  assert.equal(getMembershipRate(membership, group, rates, today).rate.standard_amount_per_person_minor, 900);
  assert.equal(getMembershipRate({ ...membership, effective_from: "2027-01-05" }, group, rates, today).rate.standard_amount_per_person_minor, 1200);
  assert.equal(getMembershipRate({ ...membership, effective_to: today }, group, rates, today), null);
  assert.equal(getMembershipRate(membership, { ...group, is_archived: true }, rates, today), null);
  assert.equal(getMembershipRate(membership, group, [], today), null);
});
test("correction delegates to exact RPC signature, reuses roster and restricts privileges", () => {
  const api = source("src/features/groups/api/groupsApi.js");
  const sql = source("supabase/migrations/20261231170000_group_membership_end_correction.sql");
  assert.match(api, /rpc\("correct_group_membership_end",\s*\{\s*p_membership_id: membershipId, p_expected_effective_to: expectedEffectiveTo, p_effective_to: effectiveTo/);
  assert.match(sql, /public\.group_assert_teacher\(\)/);
  assert.match(sql, /where id=p_membership_id and teacher_id=v_teacher for update/);
  assert.match(sql, /public\.group_require_owned\(v_member\.group_id,v_teacher,true\)/);
  assert.match(sql, /v_member\.effective_to is distinct from p_expected_effective_to/);
  assert.match(sql, /public\.group_refresh_future_rosters\(v_member\.group_id\)/);
  assert.match(sql, /revoke all on function public\.correct_group_membership_end\(uuid,date,date\) from public,anon,authenticated/);
  assert.match(sql, /grant execute on function public\.correct_group_membership_end\(uuid,date,date\) to authenticated/);
  assert.doesNotMatch(api, /\.(insert|update|upsert|delete)\(/);
  assert.equal(getGroupErrorKey({ message: "GROUP_MEMBERSHIP_END_STALE" }), "endStale");
  assert.equal(getGroupErrorKey({ message: "GROUP_MEMBERSHIP_OVERLAP" }), "overlap");
});
test("student card uses a scoped group read and shared display without group finance writes", () => {
  const api = source("src/features/groups/api/groupsApi.js");
  assert.match(api, /\.select\(MEMBERSHIP_FIELDS\)\.eq\("student_id", studentId\)/);
  const card = source("src/features/groups/components/StudentGroupMemberships.jsx");
  const detail = source("src/features/groups/components/GroupDetail.jsx");
  assert.match(card, /from "\.\/GroupRecordSummary"/);
  assert.match(detail, /from "\.\/GroupRecordSummary"/);
  assert.match(card, /getMembershipRate/);
  assert.doesNotMatch(card, /setGroupRate|setStudentLessonRate|correctGroupMembershipEnd/);
  const page = source("src/pages/TeacherStudentDetails/TeacherStudentDetails.jsx");
  assert.match(page, /<StudentGroupMemberships studentId=\{studentId\}/);
  assert.match(page, /groups\.currentIndividualRate/);
});
test("all locales include correction and separate group-card labels", () => {
  for (const lang of ["ua", "en", "ru"]) {
    const locale = JSON.parse(source(`src/locales/${lang}/translation.json`));
    for (const key of ["changeEnd","cancelScheduledEnd","newEndDate","studentCardTitle","currentIndividualRate","rateAtDate"]) {
      assert.ok(locale.groups[key], `${lang}:${key}`);
    }
    for (const event of ["membershipEndChanged","membershipEndCancelled"]) {
      assert.ok(locale.notifications.group[event].title);
      assert.ok(locale.notifications.group[event].body);
    }
  }
});
