import { useTranslation } from "react-i18next";
import { Link } from "react-router-dom";
import Button from "../../../components/common/ui/Button/Button";
import useStudentGroupMemberships from "../hooks/useStudentGroupMemberships";
import { getEffectiveState, getMembershipRate } from "../lib/groupForms";
import { getGroupErrorKey } from "../lib/groupErrors";
import { DateRange, EffectiveStatus, RateAmount, RateTiers } from "./GroupRecordSummary";
import GroupPagedList from "./GroupPagedList";
import styles from "./Groups.module.css";

const stateOrder = { current: 0, future: 1, ended: 2 };

export default function StudentGroupMemberships({ studentId, learningStatus }) {
  const { t } = useTranslation();
  const { data, loading, error, refresh } = useStudentGroupMemberships(studentId, learningStatus);
  const groups = new Map((data?.groups ?? []).map((group) => [group.id, group]));
  const rows = [...(data?.memberships ?? [])].sort((a, b) =>
    stateOrder[getEffectiveState(a, data.today)] - stateOrder[getEffectiveState(b, data.today)]);
  return <div className={styles.stack}>
    <div className={styles.row}>
      <h2>{t("groups.studentCardTitle")}</h2>
      <Link to="/teacher-dashboard/groups">{t("groups.manageGroups")}</Link>
    </div>
    {loading && <p role="status">{t("groups.loading")}</p>}
    {error && <div role="alert" className={styles.error}>
      {t(`groups.errors.${getGroupErrorKey(error)}`)}
      <Button onClick={refresh}>{t("groups.retry")}</Button>
    </div>}
    {data && <>
      <p className={styles.muted}>{t("groups.studentRateHint")}</p>
      <GroupPagedList items={rows} empty={t("groups.noStudentGroups")} renderItem={(row) => {
        const group = groups.get(row.group_id);
        const rateInfo = getMembershipRate(row, group, data.rates, data.today);
        const active = group && !group.is_archived && getEffectiveState(row, data.today) !== "ended";
        return <li className={styles.item} key={row.id}>
          <div className={styles.row}>
            <strong>{group?.name || t("groups.unavailableGroup")}</strong>
            {group?.is_archived
              ? <span className={styles.status}>{t("groups.archived")}</span>
              : <EffectiveStatus row={row} today={data.today} />}
          </div>
          <DateRange row={row} />
          {active && (rateInfo
            ? <div className={styles.groupRateSummary}>
                <p className={styles.muted}>{t("groups.rateAtDate", { date: rateInfo.date })}</p>
                <RateAmount rate={rateInfo.rate} />
                <RateTiers rate={rateInfo.rate} />
                <DateRange row={rateInfo.rate} />
              </div>
            : <p className={styles.muted}>{t("groups.noApplicableRate")}</p>)}
        </li>;
      }} />
    </>}
  </div>;
}
