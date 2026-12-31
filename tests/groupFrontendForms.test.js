import assert from "node:assert/strict";
import test from "node:test";
import {
  parseGroupAmount, MAX_GROUP_AMOUNT_MINOR, minorToInput, isEffectiveOn, getEffectiveState,
  buildMetadataPayload, buildMembershipPayload, buildRatePayload,
} from "../src/features/groups/lib/groupForms.js";
import { parseMoneyInputToMinor, minorToMoneyInputValue } from "../src/features/finance/lib/moneyInput.js";
import { formatZonedDateForInput } from "../src/features/schedule/lib/scheduleUtils.js";
import { getGroupErrorKey } from "../src/features/groups/lib/groupErrors.js";

const today = "2026-12-28";
const rate = { effectiveFrom: today, currency: "EUR", standard: "9", tiers: [{ count: "1", amount: "12" }] };
test("common decimal parser preserves existing payment behavior and exact minor units", () => {
  assert.equal(parseMoneyInputToMinor(" 0 "), 0);
  assert.equal(parseMoneyInputToMinor("12,01"), 1201);
  assert.equal(parseMoneyInputToMinor("12.01"), 1201);
  assert.equal(parseMoneyInputToMinor("1.001"), null);
  assert.equal(parseMoneyInputToMinor("1e2"), null);
  assert.equal(minorToMoneyInputValue(1200), "12");
  assert.equal(minorToMoneyInputValue(1201), "12,01");
});
test("group amount constrains positive values to the SQL range", () => {
  for (const invalid of [0, "0.00", "", "1e2", "-1", "1.001", "1,2.3", "1000000000.01", null]) {
    assert.equal(parseGroupAmount(invalid), null);
  }
  assert.equal(parseGroupAmount("0,01"), 1);
  assert.equal(parseGroupAmount("1000000000"), MAX_GROUP_AMOUNT_MINOR);
  assert.equal(minorToInput("42550"), "425,50");
  assert.equal(minorToInput(null), "");
});
test("rate payload uses per-person minor amounts and optional exact-count tiers", () => {
  assert.deepEqual(buildRatePayload(rate, today), { value: {
    effectiveFrom: today, currency: "EUR", standardMinor: 900, tiers: { 1: 1200 },
  } });
  assert.deepEqual(buildRatePayload({ ...rate, tiers: [] }, today).value.tiers, {});
  assert.equal(buildRatePayload({ ...rate, currency: "" }, today).error, "invalidRate");
});
test("reject invalid or repeated tier counts and invalid rate dates", () => {
  for (const count of ["0", "501", "1.5", "1e1", ""]) {
    assert.equal(buildRatePayload({ ...rate, tiers: [{ count, amount: "9" }] }, today).error, "invalidTier");
  }
  assert.equal(buildRatePayload({ ...rate, tiers: [...rate.tiers, { count: "01", amount: "8" }] }, today).error, "duplicateTier");
  assert.equal(buildRatePayload({ ...rate, effectiveFrom: "2026-12-27" }, today).error, "datePast");
  assert.equal(buildRatePayload({ ...rate, effectiveFrom: "2027-02-30" }, today).error, "datePast");
});
test("membership effective range is exclusive at the end; future/empty records preserved", () => {
  const row = { effective_from: today, effective_to: "2026-12-30" };
  assert.equal(isEffectiveOn(row, today), true);
  assert.equal(isEffectiveOn(row, "2026-12-30"), false);
  assert.equal(getEffectiveState(row, "2026-12-27"), "future");
  assert.equal(getEffectiveState(row, "2026-12-30"), "ended");
  assert.equal(getEffectiveState({ effective_from: "2027-01-01", effective_to: "2027-01-01" }, today), "ended");
});
test("joining and leaving require explicit date and membership identity", () => {
  const join = { studentId: "student-a", join: true, effectiveFrom: today };
  assert.deepEqual(buildMembershipPayload(join, today).value, join);
  assert.equal(buildMembershipPayload({ ...join, studentId: "" }, today).error, "studentRequired");
  const leave = { ...join, join: false, membershipFrom: "2026-12-29", membershipTo: "2027-01-01" };
  assert.equal(buildMembershipPayload(leave, today).error, "datePast");
  assert.equal(buildMembershipPayload({ ...leave, effectiveFrom: "2027-01-01" }, today).error, "datePast");
  assert.equal(buildMembershipPayload({ ...leave, effectiveFrom: "2026-12-29" }, today).value.join, false);
});
test("metadata trims required group name and does not invent descriptions", () => {
  assert.deepEqual(buildMetadataPayload({ name: " Pair ", description: " " }), { value: { name: "Pair", description: null } });
  assert.equal(buildMetadataPayload({ name: "  ", description: "" }).error, "invalidName");
  assert.equal(buildMetadataPayload({ name: "x".repeat(101), description: "" }).error, "invalidName");
});
test("teacher effective date uses the existing timezone-aware calendar helper", () => {
  const instant = "2026-12-27T22:30:00Z";
  assert.equal(formatZonedDateForInput(instant, "Europe/Kyiv"), today);
  assert.equal(formatZonedDateForInput(instant, "Europe/London"), "2026-12-27");
});
test("known server errors are translated and unknown details are not exposed", () => {
  assert.equal(getGroupErrorKey({ message: "GROUP_UNFINALIZED_LESSONS" }), "unfinalized");
  assert.equal(getGroupErrorKey({ message: "duplicate lesson_groups_active_name_idx" }), "duplicateName");
  assert.equal(getGroupErrorKey({ code: "23P01" }), "overlap");
  assert.equal(getGroupErrorKey({ message: "internal exception" }), "requestFailed");
});
