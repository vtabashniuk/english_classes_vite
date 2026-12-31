const messages = {
  GROUP_NOT_FOUND: "notFound",
  GROUP_ARCHIVED: "archivedGroup",
  GROUP_MEMBERSHIP_DATE_IN_PAST: "datePast",
  GROUP_RATE_DATE_IN_PAST: "datePast",
  GROUP_MEMBERSHIP_END_STALE: "endStale",
  GROUP_MEMBERSHIP_END_NOT_EDITABLE: "endNotEditable",
  GROUP_MEMBERSHIP_OVERLAP: "overlap",
  GROUP_MEMBERSHIP_NOT_FOUND: "membershipNotFound",
  STUDENT_NOT_FOUND: "studentNotFound",
  INVALID_GROUP_RATE_TIERS: "invalidTier",
  GROUP_UNFINALIZED_LESSONS: "unfinalized",
  LESSON_TIME_CONFLICT: "conflict",
  SCHEDULE_BLOCK_CONFLICT: "conflict",
  TEACHER_REQUIRED: "forbidden",
};

export function getGroupErrorKey(error) {
  const message = error?.message ?? "";
  const match = Object.keys(messages).find((code) => message.includes(code));
  if (match) return messages[match];
  if (message.includes("lesson_groups_active_name_idx")) return "duplicateName";
  if (error?.code === "23P01") return "overlap";
  return "requestFailed";
}
