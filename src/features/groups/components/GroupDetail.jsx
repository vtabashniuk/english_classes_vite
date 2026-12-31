import { useMemo } from "react";
import { useTranslation } from "react-i18next";
import Button from "../../../components/common/ui/Button/Button";
import { getEffectiveState, canCorrectMembershipEnd } from "../lib/groupForms";
import GroupPagedList from "./GroupPagedList";
import { EffectiveStatus, DateRange, RateAmount, RateTiers } from "./GroupRecordSummary";
import styles from "./Groups.module.css";

function MembershipHistory({ detail, today, disabled, canEdit, onJoin, onLeave, onChangeEnd }) {
  const { t } = useTranslation();
  const profiles = useMemo(() => new Map(detail.profiles.map((profile) => [profile.id, profile])), [detail.profiles]);
  const name = (studentId) => {
    const profile = profiles.get(studentId);
    return profile?.full_name || profile?.email || t("groups.unavailableStudent");
  };
  return <section className={styles.stack}>
    <div className={styles.row}>
      <h3>{t("groups.members")}</h3>
      {canEdit && <Button disabled={disabled} onClick={onJoin}>{t("groups.addMember")}</Button>}
    </div>
    <GroupPagedList items={detail.memberships} empty={t("groups.noMembers")} disabled={disabled}
      renderItem={(row) => <li className={styles.item} key={row.id}>
        <div className={styles.row}><strong>{name(row.student_id)}</strong><EffectiveStatus row={row} today={today} /></div>
        <DateRange row={row} />
        {canEdit && getEffectiveState(row, today) !== "ended" && <div>
          {canCorrectMembershipEnd(row, today)
            ? <Button disabled={disabled} onClick={() => onChangeEnd(row, name(row.student_id))}>
                {t("groups.changeEnd")}
              </Button>
            : <Button variant="warning" disabled={disabled} onClick={() => onLeave(row, name(row.student_id))}>
                {t("groups.endMembership")}
              </Button>}
        </div>}
      </li>} />
  </section>;
}

function RateHistory({ detail, today, disabled, canEdit, onRate }) {
  const { t } = useTranslation();
  return <section className={styles.stack}>
    <div className={styles.row}>
      <h3>{t("groups.rates")}</h3>
      {canEdit && <Button disabled={disabled} onClick={onRate}>{t("groups.newRate")}</Button>}
    </div>
    <GroupPagedList items={detail.rates} empty={t("groups.noRates")} disabled={disabled}
      renderItem={(row) => <li key={row.id} className={styles.item}>
        <div className={styles.row}>
          <RateAmount rate={row} />
          <EffectiveStatus row={row} today={today} />
        </div>
        <DateRange row={row} />
        <RateTiers rate={row} />
      </li>} />
  </section>;
}

export default function GroupDetail({ group, detail, today, disabled, onEdit, onArchive, onJoin, onLeave, onChangeEnd, onRate }) {
  const { t } = useTranslation();
  return <section className={`${styles.card} ${styles.stack}`}>
    <div className={styles.row}>
      <h2>{group.name}</h2>
      <span className={`${styles.status} ${!group.is_archived ? styles.current : ""}`}>
        {t(group.is_archived ? "groups.archived" : "groups.active")}
      </span>
    </div>
    {group.description && <p className={styles.description}>{group.description}</p>}
    <div className={styles.actions}>
      <Button disabled={disabled} onClick={onEdit}>{t("groups.edit")}</Button>
      <Button variant={group.is_archived ? "secondary" : "warning"} disabled={disabled} onClick={onArchive}>
        {t(group.is_archived ? "groups.restore" : "groups.archive")}
      </Button>
    </div>
    <MembershipHistory detail={detail} today={today} disabled={disabled}
      canEdit={!group.is_archived} onJoin={onJoin} onLeave={onLeave} onChangeEnd={onChangeEnd} />
    <RateHistory detail={detail} today={today} disabled={disabled}
      canEdit={!group.is_archived} onRate={onRate} />
  </section>;
}
