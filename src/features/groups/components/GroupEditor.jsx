import { useEffect, useRef } from "react";
import { useTranslation } from "react-i18next";
import Button from "../../../components/common/ui/Button/Button";
import { FINANCE_CURRENCIES } from "../../../constants/finance";
import styles from "./Groups.module.css";

function DateField({ draft, today, change, busy, end, label }) {
  const { t } = useTranslation();
  return <label className={styles.field}>{label || t("groups.effectiveFrom")}
    <input type="date" required min={draft.membershipFrom > today ? draft.membershipFrom : today}
      max={end || undefined} value={draft.effectiveFrom} disabled={busy}
      onChange={(event) => change({ effectiveFrom: event.target.value })} />
  </label>;
}

function MetadataFields({ draft, change, busy }) {
  const { t } = useTranslation();
  return <>
    <label className={styles.field}>{t("groups.name")}
      <input required maxLength={100} value={draft.name} disabled={busy}
        onChange={(event) => change({ name: event.target.value })} />
    </label>
    <label className={styles.field}>{t("groups.description")}
      <textarea maxLength={2000} rows={3} value={draft.description} disabled={busy}
        onChange={(event) => change({ description: event.target.value })} />
    </label>
  </>;
}

function MembershipFields({ draft, students, change, today, busy }) {
  const { t } = useTranslation();
  return <>
    {draft.join ? <label className={styles.field}>{t("groups.student")}
      <select required value={draft.studentId} disabled={busy}
        onChange={(event) => change({ studentId: event.target.value })}>
        <option value="">{t("groups.chooseStudent")}</option>
        {students.map((student) => <option key={student.id} value={student.id}>
          {student.full_name || student.email}
        </option>)}
      </select>
    </label> : <p>{draft.studentName}</p>}
    <DateField draft={draft} today={today} change={change} busy={busy} end={draft.membershipTo} />
    <p className={styles.muted}>{t(draft.join ? "groups.joinHint" : "groups.leaveHint")}</p>
  </>;
}

function MembershipEndFields({ draft, change, today, busy }) {
  const { t } = useTranslation();
  return <>
    <p>{draft.studentName}</p>
    <p className={styles.muted}>{t("groups.scheduledEnd", { date: draft.membershipTo })}</p>
    <label className={styles.checkField}>
      <input type="checkbox" checked={draft.cancelEnd} disabled={busy}
        onChange={(event) => change({ cancelEnd: event.target.checked })} />
      {t("groups.cancelScheduledEnd")}
    </label>
    {!draft.cancelEnd && <DateField draft={draft} change={change} today={today} busy={busy}
      label={t("groups.newEndDate")} />}
    <p className={styles.muted}>{t("groups.changeEndHint")}</p>
  </>;
}

function RateFields({ draft, change, today, busy }) {
  const { t } = useTranslation();
  const replaceTier = (index, next) => change({ tiers: draft.tiers.map((tier, i) => i === index ? { ...tier, ...next } : tier) });
  return <>
    <DateField draft={draft} today={today} change={change} busy={busy} />
    <div className={styles.fields}>
      <label className={styles.field}>{t("groups.currency")}
        <select required value={draft.currency} disabled={busy} onChange={(event) => change({ currency: event.target.value })}>
          <option value="">{t("groups.chooseCurrency")}</option>
          {FINANCE_CURRENCIES.map((currency) => <option key={currency}>{currency}</option>)}
        </select>
      </label>
      <label className={styles.field}>{t("groups.standardRate")}
        <input required inputMode="decimal" value={draft.standard} disabled={busy}
          onChange={(event) => change({ standard: event.target.value })} />
      </label>
    </div>
    <p className={styles.muted}>{t("groups.rateHint")}</p>
    {draft.tiers.map((tier, index) => <div className={styles.tier} key={tier.key}>
      <label className={styles.field}>{t("groups.presentCount")}
        <input required type="number" min="1" max="500" step="1" value={tier.count} disabled={busy}
          onChange={(event) => replaceTier(index, { count: event.target.value })} />
      </label>
      <label className={styles.field}>{t("groups.ratePerPerson")}
        <input required inputMode="decimal" value={tier.amount} disabled={busy}
          onChange={(event) => replaceTier(index, { amount: event.target.value })} />
      </label>
      <Button disabled={busy} onClick={() => change({ tiers: draft.tiers.filter((_, i) => i !== index) })}>{t("groups.removeTier")}</Button>
    </div>)}
    <Button disabled={busy || draft.tiers.length >= 500}
      onClick={() => change({ tiers: [...draft.tiers, { key: crypto.randomUUID(), count: "", amount: "" }] })}>
      {t("groups.addTier")}
    </Button>
  </>;
}

export default function GroupEditor({ editor, today, students, onChange, onSubmit, onCancel, busy, error }) {
  const { t } = useTranslation();
  const titleRef = useRef(null);
  useEffect(() => {
    titleRef.current?.focus();
  }, []);
  const props = { draft: editor.draft, change: onChange, today, busy, students };
  return <section className={`${styles.card} ${styles.editor} ${styles.stack}`} aria-labelledby="group-editor-title">
    <h2 ref={titleRef} tabIndex={-1} id="group-editor-title">{t(`groups.editor.${editor.kind}`)}</h2>
    <form className={styles.form} onSubmit={onSubmit}>
      {["create", "edit"].includes(editor.kind) && <MetadataFields {...props} />}
      {["join", "leave"].includes(editor.kind) && <MembershipFields {...props} />}
      {editor.kind === "changeEnd" && <MembershipEndFields {...props} />}
      {editor.kind === "rate" && <RateFields {...props} />}
      {error && <p className={styles.error} role="alert">{t(`groups.errors.${error}`)}</p>}
      <div className={styles.actions}>
        <Button disabled={busy} onClick={onCancel}>{t("groups.cancel")}</Button>
        <Button type="submit" variant="primary" disabled={busy}>{t(busy ? "groups.saving" : "groups.save")}</Button>
      </div>
    </form>
  </section>;
}
