import { supabase } from "../../../shared/api/supabaseClient";
import { getStudentsByIds } from "../../profiles/api/profilesApi";

const GROUP_FIELDS = "id, name, description, is_archived, has_scheduled, created_at, updated_at";
const MEMBERSHIP_FIELDS = "id, group_id, student_id, effective_from, effective_to";
const RATE_FIELDS = "id, group_id, effective_from, effective_to, currency, standard_amount_per_person_minor, created_at, group_rate_tiers(present_count, amount_per_person_minor)";
const PAGE_SIZE = 100;

// Explicit, stable range reads avoid silently truncating history at the API row limit.
async function readAll(query) {
  const rows = [];
  for (let offset = 0; ; offset += PAGE_SIZE) {
    const { data, error } = await query().range(offset, offset + PAGE_SIZE - 1);
    if (error) return { data: null, error };
    rows.push(...(data ?? []));
    if ((data?.length ?? 0) < PAGE_SIZE) return { data: rows, error: null };
  }
}

// Teacher-only data. RLS owns tenant scoping; no role or teacher id is trusted from the UI.
export const listTeacherGroups = () => readAll(() =>
  supabase.from("lesson_groups").select(GROUP_FIELDS).order("name").order("id"),
);

export const listGroupMemberships = (groupId) => readAll(() =>
  supabase.from("group_memberships")
    .select(MEMBERSHIP_FIELDS)
    .eq("group_id", groupId).order("effective_from", { ascending: false }).order("id"),
);

export const listGroupRateVersions = (groupId) => readAll(() =>
  supabase.from("group_rate_versions")
    .select(RATE_FIELDS)
    .eq("group_id", groupId).order("effective_from", { ascending: false })
    .order("created_at", { ascending: false }).order("id"),
);

// Scoped teacher read model for a single student's card. Raw group data is
// teacher-only under RLS; the student portal does not call this API.
export async function listTeacherStudentGroups(studentId) {
  const memberships = await readAll(() => supabase.from("group_memberships")
    .select(MEMBERSHIP_FIELDS).eq("student_id", studentId)
    .order("effective_from", { ascending: false }).order("id"));
  if (memberships.error) return memberships;
  const ids = [...new Set(memberships.data.map((row) => row.group_id))];
  const groups = [];
  const rates = [];
  for (let offset = 0; offset < ids.length; offset += PAGE_SIZE) {
    const batch = ids.slice(offset, offset + PAGE_SIZE);
    const [groupResult, rateResult] = await Promise.all([
      readAll(() => supabase.from("lesson_groups").select(GROUP_FIELDS).in("id", batch).order("id")),
      readAll(() => supabase.from("group_rate_versions").select(RATE_FIELDS).in("group_id", batch)
        .order("effective_from", { ascending: false }).order("created_at", { ascending: false }).order("id")),
    ]);
    if (groupResult.error || rateResult.error) return { data: null, error: groupResult.error || rateResult.error };
    groups.push(...groupResult.data);
    rates.push(...rateResult.data);
  }
  return { data: { memberships: memberships.data, groups, rates }, error: null };
}

export async function listGroupMemberProfiles(memberships) {
  const ids = [...new Set(memberships.map((row) => row.student_id))];
  const profiles = [];
  for (let offset = 0; offset < ids.length; offset += PAGE_SIZE) {
    const { data, error } = await getStudentsByIds(ids.slice(offset, offset + PAGE_SIZE));
    if (error) return { data: null, error };
    profiles.push(...(data ?? []));
  }
  return { data: profiles, error: null };
}

export const createLessonGroup = ({ name, description }) =>
  supabase.rpc("create_lesson_group", { p_name: name, p_description: description });
export const updateLessonGroup = ({ groupId, name, description }) =>
  supabase.rpc("update_lesson_group", { p_group_id: groupId, p_name: name, p_description: description });
export const setGroupMembership = ({ groupId, studentId, effectiveFrom, join }) =>
  supabase.rpc("set_group_membership", {
    p_group_id: groupId, p_student_id: studentId, p_effective_from: effectiveFrom, p_join: join,
  });
export const correctGroupMembershipEnd = ({ membershipId, expectedEffectiveTo, effectiveTo }) =>
  supabase.rpc("correct_group_membership_end", {
    p_membership_id: membershipId, p_expected_effective_to: expectedEffectiveTo, p_effective_to: effectiveTo,
  });
export const setGroupRate = ({ groupId, effectiveFrom, currency, standardMinor, tiers }) =>
  supabase.rpc("set_group_rate", {
    p_group_id: groupId, p_effective_from: effectiveFrom,
    p_currency: currency, p_standard_minor: standardMinor, p_tiers: tiers,
  });
export const setGroupArchived = ({ groupId, archived }) =>
  supabase.rpc("set_lesson_group_archived", { p_group_id: groupId, p_archived: archived });
