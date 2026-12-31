import { useTranslation } from "react-i18next";
import { formatFinanceMoney } from "../../../utils/formatFinanceMoney";
import { getEffectiveState } from "../lib/groupForms";
import styles from "./Groups.module.css";

export function EffectiveStatus({ row, today }) {
  const { t } = useTranslation();
  const state = getEffectiveState(row, today);
  return <span className={`${styles.status} ${state === "current" ? styles.current : ""}`}>
    {t(`groups.state.${state}`)}
  </span>;
}

export function DateRange({ row }) {
  const { t } = useTranslation();
  return <p className={styles.muted}>{t("groups.dateRange", {
    from: row.effective_from, to: row.effective_to || t("groups.openEnded"),
  })}</p>;
}

export function RateAmount({ rate }) {
  const { t, i18n } = useTranslation();
  return <strong>{t("groups.standardRate")}: {formatFinanceMoney(
    rate.standard_amount_per_person_minor, rate.currency, i18n.resolvedLanguage || i18n.language,
  )}</strong>;
}

export function RateTiers({ rate }) {
  const { t, i18n } = useTranslation();
  const language = i18n.resolvedLanguage || i18n.language;
  return [...(rate.group_rate_tiers ?? [])].sort((a, b) => a.present_count - b.present_count).map((tier) =>
    <p className={styles.muted} key={tier.present_count}>{t("groups.tierLabel", {
      count: tier.present_count,
      amount: formatFinanceMoney(tier.amount_per_person_minor, rate.currency, language),
    })}</p>);
}
