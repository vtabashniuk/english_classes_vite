import { useEffect, useState, useCallback } from "react";
import { listTeacherGroups, listGroupMemberships, listGroupRateVersions, listGroupMemberProfiles } from "../api/groupsApi";
import { listActiveStudents } from "../../profiles/api/profilesApi";
import { getMyTeacherScheduleSettings } from "../../settings/api/teacherSettingsApi";
import { formatZonedDateForInput } from "../../schedule/lib/scheduleUtils";

async function readWorkspace() {
  const [groups, students, settings] = await Promise.all([
    listTeacherGroups(), listActiveStudents(), getMyTeacherScheduleSettings(),
  ]);
  for (const result of [groups, students, settings]) {
    if (result.error) throw result.error;
  }
  if (!settings.data?.schedule_timezone) throw new Error("TEACHER_TIMEZONE_REQUIRED");
  return {
    groups: groups.data ?? [], students: students.data ?? [],
    today: formatZonedDateForInput(new Date(), settings.data.schedule_timezone),
  };
}

async function readDetail(groupId) {
  const [memberships, rates] = await Promise.all([
    listGroupMemberships(groupId), listGroupRateVersions(groupId),
  ]);
  for (const result of [memberships, rates]) {
    if (result.error) throw result.error;
  }
  const profiles = await listGroupMemberProfiles(memberships.data ?? []);
  if (profiles.error) throw profiles.error;
  return { memberships: memberships.data ?? [], rates: rates.data ?? [], profiles: profiles.data ?? [] };
}

export default function useGroupsWorkspace(groupId) {
  const [revision, setRevision] = useState(0);
  const [workspace, setWorkspace] = useState(null);
  const [detail, setDetail] = useState(null);
  const refresh = useCallback(() => setRevision((value) => value + 1), []);

  useEffect(() => {
    let active = true;
    readWorkspace().then(
      (data) => { if (active) setWorkspace({ revision, data }); },
      (error) => { if (active) setWorkspace({ revision, error }); },
    );
    return () => { active = false; };
  }, [revision]);

  useEffect(() => {
    if (!groupId) return undefined;
    let active = true;
    readDetail(groupId).then(
      (data) => { if (active) setDetail({ groupId, revision, data }); },
      (error) => { if (active) setDetail({ groupId, revision, error }); },
    );
    return () => { active = false; };
  }, [groupId, revision]);

  // Never present data from a stale group or a previous refresh as current.
  const current = workspace?.revision === revision ? workspace : null;
  const currentDetail = detail?.groupId === groupId && detail?.revision === revision ? detail : null;
  return {
    workspace: current?.data, workspaceError: current?.error, workspaceLoading: !current,
    detail: currentDetail?.data, detailError: currentDetail?.error, detailLoading: Boolean(groupId && !currentDetail),
    refresh,
  };
}
