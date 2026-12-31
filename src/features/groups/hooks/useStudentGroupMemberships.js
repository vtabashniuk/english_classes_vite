import { useCallback, useEffect, useState } from "react";
import { listTeacherStudentGroups } from "../api/groupsApi";
import { getMyTeacherScheduleSettings } from "../../settings/api/teacherSettingsApi";
import { formatZonedDateForInput } from "../../schedule/lib/scheduleUtils";

async function loadStudentGroups(studentId) {
  const [result, settings] = await Promise.all([
    listTeacherStudentGroups(studentId), getMyTeacherScheduleSettings(),
  ]);
  if (result.error || settings.error) throw result.error || settings.error;
  if (!settings.data?.schedule_timezone) throw new Error("TEACHER_TIMEZONE_REQUIRED");
  return {
    ...result.data,
    today: formatZonedDateForInput(new Date(), settings.data.schedule_timezone),
  };
}

export default function useStudentGroupMemberships(studentId, learningStatus) {
  const [revision, setRevision] = useState(0);
  const [state, setState] = useState(null);
  const refresh = useCallback(() => setRevision((value) => value + 1), []);
  useEffect(() => {
    let active = true;
    loadStudentGroups(studentId).then(
      (data) => { if (active) setState({ studentId, learningStatus, revision, data }); },
      (error) => { if (active) setState({ studentId, learningStatus, revision, error }); },
    );
    return () => { active = false; };
    // Reload after lifecycle changes; inactive may have automatically ended memberships.
  }, [studentId, learningStatus, revision]);

  const current = state?.studentId === studentId && state?.learningStatus === learningStatus
    && state?.revision === revision ? state : null;
  return { data: current?.data, error: current?.error, loading: !current, refresh };
}
