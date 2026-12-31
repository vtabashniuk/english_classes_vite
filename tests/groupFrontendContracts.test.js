import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
const source = (file) => readFileSync(new URL(`../${file}`, import.meta.url), "utf8");
const api = source("src/features/groups/api/groupsApi.js");
const workspace = source("src/features/groups/components/GroupsWorkspace.jsx");

test("group mutations use the actual scoped SQL RPC signatures, not direct table writes", () => {
  const signatures = {
    create_lesson_group: ["p_name", "p_description"],
    update_lesson_group: ["p_group_id", "p_name", "p_description"],
    set_group_membership: ["p_group_id", "p_student_id", "p_effective_from", "p_join"],
    set_group_rate: ["p_group_id", "p_effective_from", "p_currency", "p_standard_minor", "p_tiers"],
    set_lesson_group_archived: ["p_group_id", "p_archived"],
  };
  const sql = source("supabase/migrations/20261227231000_group_lessons_scheduling.sql")
    + source("supabase/migrations/20261227232000_group_lessons_settlement.sql");
  for (const [name, keys] of Object.entries(signatures)) {
    const call = api.match(new RegExp(`rpc\\("${name}",\\s*\\{([^}]+)\\}`));
    assert.ok(call, name);
    assert.deepEqual([...call[1].matchAll(/(p_\w+):/g)].map((match) => match[1]), keys);
    const signature = sql.match(new RegExp(`function public\\.${name}\\(\\s*([^)]*)\\)`));
    assert.ok(signature, name);
    for (const key of keys) assert.ok(signature[1].includes(key), `${name}:${key}`);
  }
  assert.doesNotMatch(api, /\.(insert|update|upsert|delete)\(/);
  assert.doesNotMatch(api, /student_lesson_reservations/);
});
test("teacher-only navigation and shared components preserve feature boundaries", () => {
  const router = source("src/router.jsx");
  const teacherRoute = router.slice(router.indexOf('path: "/teacher-dashboard"'), router.indexOf('path: "/auth/google/callback"'));
  assert.match(teacherRoute, /allowedRoles=\{\["teacher"\]\}/);
  assert.match(teacherRoute, /path: "groups",\s*element: showPage\(TeacherGroups\)/);
  assert.equal(router.match(/path: "groups"/g).length, 1);
  assert.match(workspace, /shared\/dialog\/ConfirmDialog/);
  assert.match(workspace, /shared\/unsavedChanges\/useUnsavedChangesGuard/);
  assert.match(workspace, /shared\/toast\/useToast/);
  assert.match(source("src/features/groups/components/GroupPagedList.jsx"), /shared\/pagination\/PaginationControls/);
  assert.match(source("src/pages/TeacherStudentDetails/TeacherStudentDetails.jsx"), /finance\/lib\/moneyInput/);
});
test("all group UI and backend group notification events have matching UA/EN/RU keys", () => {
  const languages = ["en", "ua", "ru"].map((lang) => JSON.parse(source(`src/locales/${lang}/translation.json`)));
  const flatten = (object, prefix = "") => Object.entries(object).flatMap(([key, value]) =>
    typeof value === "object" && value !== null ? flatten(value, `${prefix}${key}.`) : [`${prefix}${key}`]).sort();
  const keys = flatten(languages[0].groups);
  const notificationKeys = flatten(languages[0].notifications.group);
  for (const locale of languages) {
    assert.deepEqual(flatten(locale.groups), keys);
    assert.deepEqual(flatten(locale.notifications.group), notificationKeys);
    assert.ok(locale.dashboardNav.groups);
    for (const event of ["membership", "rateChanged", "scheduled", "moved", "optOut", "settled", "generationSkipped", "resumeConflict", "outcomeRequired"]) {
      assert.ok(locale.notifications.group[event].title);
      assert.ok(locale.notifications.group[event].body);
    }
  }
});
