import { FINANCE_CURRENCIES } from "../../../constants/finance.js";
import { parseMoneyInputToMinor, minorToMoneyInputValue } from "../../finance/lib/moneyInput.js";

export const MAX_GROUP_AMOUNT_MINOR = 100_000_000_000;

// Parse decimal input exactly; do not use binary floating point multiplication.
export function parseGroupAmount(value) {
  const minor = parseMoneyInputToMinor(String(value ?? ""));
  return Number.isSafeInteger(minor) && minor > 0 && minor <= MAX_GROUP_AMOUNT_MINOR ? minor : null;
}

export const minorToInput = (minor) => {
  if (minor == null || !Number.isSafeInteger(Number(minor))) return "";
  return minorToMoneyInputValue(minor);
};

export const isEffectiveOn = (row, date) =>
  row.effective_from <= date && (!row.effective_to || date < row.effective_to);

export function getEffectiveState(row, date) {
  if (row.effective_to && row.effective_to <= row.effective_from) return "ended";
  if (row.effective_from > date) return "future";
  return isEffectiveOn(row, date) ? "current" : "ended";
}

function isCalendarDate(value) {
  if (!/^\d{4}-\d{2}-\d{2}$/.test(value ?? "")) return false;
  const parsed = new Date(`${value}T00:00:00Z`);
  return Number.isFinite(parsed.getTime()) && parsed.toISOString().slice(0, 10) === value;
}

export function buildRatePayload(draft, today) {
  if (!isCalendarDate(draft.effectiveFrom) || draft.effectiveFrom < today) return { error: "datePast" };
  if (!FINANCE_CURRENCIES.includes(draft.currency)) return { error: "invalidRate" };
  const standardMinor = parseGroupAmount(draft.standard);
  if (standardMinor === null) return { error: "invalidRate" };
  const tiers = {};
  for (const tier of draft.tiers) {
    const count = Number(tier.count);
    const amount = parseGroupAmount(tier.amount);
    if (!/^\d+$/.test(String(tier.count)) || !Number.isInteger(count) || count < 1 || count > 500 || amount === null) {
      return { error: "invalidTier" };
    }
    if (Object.hasOwn(tiers, count)) return { error: "duplicateTier" };
    tiers[count] = amount;
  }
  return { value: { effectiveFrom: draft.effectiveFrom, currency: draft.currency, standardMinor, tiers } };
}

export function buildMetadataPayload(draft) {
  const name = draft.name.trim();
  const description = draft.description.trim();
  return name && name.length <= 100 && description.length <= 2000
    ? { value: { name, description: description || null } }
    : { error: "invalidName" };
}

export function buildMembershipPayload(draft, today) {
  if (!draft.studentId) return { error: "studentRequired" };
  if (!isCalendarDate(draft.effectiveFrom) || draft.effectiveFrom < today || (!draft.join && (
    draft.effectiveFrom < draft.membershipFrom || (draft.membershipTo && draft.effectiveFrom >= draft.membershipTo)
  ))) return { error: "datePast" };
  return { value: { studentId: draft.studentId, effectiveFrom: draft.effectiveFrom, join: draft.join } };
}

// Only a still-pending, nonempty membership end is correctable. A new join is
// the separate flow for a membership that has already ended.
export const canCorrectMembershipEnd = (row, today) =>
  Boolean(row.effective_to && row.effective_to > today && row.effective_to > row.effective_from);

export function buildMembershipEndPayload(draft, today) {
  if (!draft.membershipId || !canCorrectMembershipEnd({
    effective_from: draft.membershipFrom, effective_to: draft.membershipTo,
  }, today)) return { error: "endNotEditable" };
  if (!draft.cancelEnd && (!isCalendarDate(draft.effectiveFrom) ||
      draft.effectiveFrom < today || draft.effectiveFrom < draft.membershipFrom)) {
    return { error: "datePast" };
  }
  return { value: {
    membershipId: draft.membershipId,
    expectedEffectiveTo: draft.membershipTo,
    effectiveTo: draft.cancelEnd ? null : draft.effectiveFrom,
  } };
}

// Display a reference rate at the relevant membership date; not a charge or
// a replacement for the student's separate individual tariff.
export function getMembershipRate(row, group, rates, today) {
  if (!group || group.is_archived || getEffectiveState(row, today) === "ended") return null;
  const date = row.effective_from > today ? row.effective_from : today;
  const rate = rates.find((item) => item.group_id === row.group_id && isEffectiveOn(item, date));
  return rate ? { date, rate } : null;
}
