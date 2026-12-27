import { useEffect, useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { useAuth } from "../../../context/useAuth";
import Button from "../../../components/common/ui/Button/Button";
import useToast from "../../../shared/toast/useToast";
import { getTeacherPaymentAccounts } from "../api/financeApi";
import { getMyTeacherPaymentInstructions, saveTeacherPaymentInstructions } from "../api/paymentInstructionsApi";
import styles from "./TeacherPaymentInstructionsSection.module.css";

const blank = () => ({
  displayName: "", recipientName: "", iban: "", bankName: "", paymentPurpose: "", notes: "",
  paymentUrl: "", qrImageUrl: "", isPublished: false,
});
const fromRow = (item) => ({
  displayName: item.display_name ?? "", recipientName: item.recipient_name ?? "", iban: item.iban ?? "", bankName: item.bank_name ?? "",
  paymentPurpose: item.payment_purpose ?? "", notes: item.notes ?? "",
  paymentUrl: item.payment_url ?? "", qrImageUrl: item.qr_image_url ?? "",
  isPublished: Boolean(item.is_published),
});
const validHttps = (value) => !value || /^https:\/\/[^\s/]+(?:\/[^\s]*)?$/i.test(value);

const TeacherPaymentInstructionsSection = ({ onDirtyChange, accountsRevision = 0 }) => {
  const { t } = useTranslation();
  const { user } = useAuth();
  const toast = useToast();
  const [accounts, setAccounts] = useState([]);
  const [rows, setRows] = useState([]);
  const [selectedId, setSelectedId] = useState("");
  const [legacyId, setLegacyId] = useState("");
  const [item, setItem] = useState(blank);
  const [savedItem, setSavedItem] = useState(blank);
  const [loading, setLoading] = useState(true);
  const [saving, setSaving] = useState(false);
  const [error, setError] = useState("");

  useEffect(() => {
    if (!user?.id) return undefined;
    let active = true;
    Promise.all([getTeacherPaymentAccounts(), getMyTeacherPaymentInstructions(user.id)])
      .then(([a, r]) => {
        if (!active) return;
        if (a.error || r.error) throw a.error || r.error;
        setAccounts(a.data ?? []);
        setRows(r.data ?? []);
      }).catch((cause) => {
        console.error("Payment instructions load error:", cause);
        if (active) setError(t("paymentInstructions.loadError"));
      }).finally(() => { if (active) setLoading(false); });
    return () => { active = false; };
  }, [user?.id, t, accountsRevision]);

  const eligibleAccounts = useMemo(() => accounts.filter(a => a.owner_type === "pe" && a.account_type === "bank_account" && a.is_active), [accounts]);
  const selected = eligibleAccounts.find(a => a.id === selectedId);
  const linkedRow = rows.find(r => r.payment_account_id === selectedId);
  const legacyRows = rows.filter(r => !r.payment_account_id);
  const dirty = JSON.stringify(item) !== JSON.stringify(savedItem) || Boolean(legacyId);
  useEffect(() => { onDirtyChange?.(!loading && dirty); }, [onDirtyChange, loading, dirty]);

  const selectAccount = (id) => {
    setSelectedId(id); setLegacyId(""); setError("");
    const row = rows.find(r => r.payment_account_id === id);
    const next = row ? fromRow(row) : blank();
    setItem(next); setSavedItem(next);
  };
  const selectLegacy = (id) => {
    setLegacyId(id);
    const row = legacyRows.find(r => r.id === id);
    const next = row ? fromRow(row) : blank();
    // Legacy is always a draft; publication requires explicit teacher action.
    next.isPublished = false;
    setItem(next); setSavedItem(next);
    setError("");
  };
  const edit = (key, value) => { setItem(old => ({ ...old, [key]: value })); };
  const save = async (event) => {
    event.preventDefault(); setError("");
    if (!selected) return;
    if (!validHttps(item.paymentUrl.trim()) || !validHttps(item.qrImageUrl.trim())) {
      setError(t("paymentInstructions.invalidUrl")); return;
    }
    try {
      setSaving(true);
      const { data, error: saveError } = await saveTeacherPaymentInstructions(user.id, selected, item, legacyId || null);
      if (saveError) throw saveError;
      setRows(old => [...old.filter(r => r.id !== data.id && r.payment_account_id !== selected.id), data]);
      setLegacyId(""); setSavedItem({ ...item });
      toast.success(t("paymentInstructions.saved"));
    } catch (cause) {
      console.error("Payment instructions save error:", cause);
      setError(t("paymentInstructions.saveError"));
    } finally { setSaving(false); }
  };
  const fields = [
    ["displayName", "publicName"], ["recipientName", "recipient"], ["iban", "iban"], ["bankName", "bank"],
    ["paymentPurpose", "purpose"], ["paymentUrl", "paymentUrl"], ["qrImageUrl", "qrImageUrl"],
  ];
  return (
    <section id="payment-instructions" className={styles.card}>
      <h2>{t("paymentInstructions.title")}</h2>
      <p className={styles.hint}>{t("accountManagement.instructionsDescription")}</p>
      {loading ? <p>{t("common.loading")}</p> : (
        <form onSubmit={save} className={styles.form}>
          <label>{t("accountManagement.publishAccount")}
            <select value={selectedId} disabled={saving || dirty} onChange={e => selectAccount(e.target.value)}>
              <option value="">{t("accountManagement.chooseAccount")}</option>
              {eligibleAccounts.map(a => <option key={a.id} value={a.id}>{a.name} · {a.currency}</option>)}
            </select>
          </label>
          {eligibleAccounts.length === 0 && <p className={styles.hint}>{t("accountManagement.noPeAccounts")}</p>}
          {selected && !linkedRow && legacyRows.some(r => r.currency === selected.currency) && (
            <label>{t("accountManagement.legacyLabel")}
              <select value={legacyId} disabled={saving} onChange={e => selectLegacy(e.target.value)}>
                <option value="">{t("accountManagement.newDetails")}</option>
                {legacyRows.filter(r => r.currency === selected.currency).map(r => (
                  <option key={r.id} value={r.id}>{r.recipient_name || r.currency} · {t("accountManagement.legacyDraft")}</option>
                ))}
              </select>
            </label>
          )}
          {selected && <>
            {fields.map(([key, label]) => (
              <label key={key}>{t(`paymentInstructions.${label}`)}
                <input type={key.endsWith("Url") ? "url" : "text"} maxLength={key === "paymentPurpose" ? 250 : key.endsWith("Url") ? 1000 : 200}
                  value={item[key]} disabled={saving} onChange={e => edit(key, e.target.value)} />
              </label>
            ))}
            <label>{t("paymentInstructions.notes")}
              <textarea rows={3} maxLength={1000} value={item.notes} disabled={saving} onChange={e => edit("notes", e.target.value)} />
            </label>
            <label className={styles.checkbox}>
              <input type="checkbox" checked={item.isPublished} disabled={saving} onChange={e => edit("isPublished", e.target.checked)} />
              {t("paymentInstructions.publish")}
            </label>
            <p className={styles.hint}>{t("paymentInstructions.qrHelp")}</p>
            <div className={styles.formActions}>
              {dirty && (
                <Button type="button" variant="secondary" disabled={saving} onClick={() => {
                  setLegacyId("");
                  const next = linkedRow ? fromRow(linkedRow) : blank();
                  setItem(next);
                  setSavedItem(next);
                  setError("");
                }}>
                  {t("accountManagement.discard")}
                </Button>
              )}
              <Button type="submit" variant="primary" disabled={saving || (!dirty && Boolean(linkedRow))}>
                {saving ? t("paymentInstructions.saving") : t("paymentInstructions.save")}
              </Button>
            </div>
          </>}
          {error && <p role="alert" className={styles.error}>{error}</p>}
        </form>
      )}
    </section>
  );
};
export default TeacherPaymentInstructionsSection;
