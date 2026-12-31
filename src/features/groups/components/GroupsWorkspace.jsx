import { useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import Button from "../../../components/common/ui/Button/Button";
import useToast from "../../../shared/toast/useToast";
import ConfirmDialog from "../../../shared/dialog/ConfirmDialog";
import useUnsavedChangesGuard from "../../../shared/unsavedChanges/useUnsavedChangesGuard";
import UnsavedChangesDialog from "../../../shared/unsavedChanges/UnsavedChangesDialog";
import { createLessonGroup, updateLessonGroup, setGroupMembership, correctGroupMembershipEnd, setGroupRate, setGroupArchived } from "../api/groupsApi";
import useGroupsWorkspace from "../hooks/useGroupsWorkspace";
import { buildMetadataPayload, buildRatePayload, buildMembershipPayload, buildMembershipEndPayload, isEffectiveOn, minorToInput } from "../lib/groupForms";
import { getGroupErrorKey } from "../lib/groupErrors";
import GroupDetail from "./GroupDetail";
import GroupEditor from "./GroupEditor";
import GroupPagedList from "./GroupPagedList";
import styles from "./Groups.module.css";

export default function GroupsWorkspace() {
  const { t } = useTranslation();
  const toast = useToast();
  const guard = useUnsavedChangesGuard();
  const [groupId, setGroupId] = useState(null);
  const [showArchived, setShowArchived] = useState(false);
  const [editor, setEditor] = useState(null);
  const [error, setError] = useState(null);
  const [confirmation, setConfirmation] = useState(null);
  const [busy, setBusy] = useState(false);
  const lock = useRef(false);
  const { workspace, workspaceError, workspaceLoading, detail, detailError, detailLoading, refresh } = useGroupsWorkspace(groupId);
  const group = workspace?.groups.find((item) => item.id === groupId);
  const today = workspace?.today ?? "";
  const visibleGroups = workspace?.groups.filter((item) => item.is_archived === showArchived) ?? [];
  const discardOptions = {
    title: t("groups.unsavedTitle"), description: t("groups.unsavedBody"),
    confirmLabel: t("groups.discard"), cancelLabel: t("groups.stay"), variant: "danger",
  };

  const openEditor = (kind, draft) => {
    if (editor || lock.current) return;
    setEditor({ kind, draft, initial: draft });
    setError(null);
  };
  const updateDraft = (patch) => {
    const draft = { ...editor.draft, ...patch };
    setEditor({ ...editor, draft });
    guard.setFormDirty("groupEditor", JSON.stringify(draft) !== JSON.stringify(editor.initial));
    setError(null);
  };
  const resetEditor = () => {
    guard.setFormDirty("groupEditor", false);
    setEditor(null);
    setError(null);
  };
  const closeEditor = () => {
    if (lock.current) return;
    if (guard.isDirty) setConfirmation("discard");
    else resetEditor();
  };
  const toggleGroupFilter = (archived) => {
    setShowArchived(archived);
    setGroupId(null);
  };
  const openRate = () => {
    const current = detail.rates.find((rate) => isEffectiveOn(rate, today));
    openEditor("rate", {
      effectiveFrom: today, currency: current?.currency ?? "",
      standard: current ? minorToInput(current.standard_amount_per_person_minor) : "",
      tiers: (current?.group_rate_tiers ?? []).map((tier) => ({
        key: String(tier.present_count), count: String(tier.present_count), amount: minorToInput(tier.amount_per_person_minor),
      })),
    });
  };

  const submit = async (event) => {
    event.preventDefault();
    if (lock.current || !editor || !workspace || (editor.kind !== "create" && !group)) return;
    const kind = editor.kind;
    const validated = kind === "rate" ? buildRatePayload(editor.draft, today)
      : kind === "changeEnd" ? buildMembershipEndPayload(editor.draft, today)
      : ["join", "leave"].includes(kind) ? buildMembershipPayload(editor.draft, today)
      : buildMetadataPayload(editor.draft);
    if (validated.error) { setError(validated.error); return; }
    lock.current = true;
    setBusy(true);
    try {
      const payload = { ...validated.value, groupId };
      const result = await (kind === "create" ? createLessonGroup(payload)
        : kind === "edit" ? updateLessonGroup(payload)
        : kind === "rate" ? setGroupRate(payload)
        : kind === "changeEnd" ? correctGroupMembershipEnd(payload)
        : setGroupMembership(payload));
      if (result.error) throw result.error;
      if (kind === "create") {
        setShowArchived(false);
        setGroupId(result.data);
      }
      resetEditor();
      toast.success(t("groups.saved"));
      refresh();
    } catch (requestError) {
      setError(getGroupErrorKey(requestError));
    } finally {
      lock.current = false;
      setBusy(false);
    }
  };

  const archive = async () => {
    if (lock.current || editor || !group) return;
    lock.current = true;
    setConfirmation(null);
    setBusy(true);
    try {
      const archived = !group.is_archived;
      const result = await setGroupArchived({ groupId: group.id, archived });
      if (result.error) throw result.error;
      setShowArchived(archived);
      toast.success(t("groups.saved"));
      refresh();
    } catch (requestError) {
      toast.error(t(`groups.errors.${getGroupErrorKey(requestError)}`));
    } finally {
      lock.current = false;
      setBusy(false);
    }
  };

  const confirmationOptions = confirmation === "discard" ? discardOptions : {
    title: t(group?.is_archived ? "groups.restore" : "groups.archive"),
    description: t(group?.is_archived ? "groups.restoreWarning" : "groups.archiveWarning"),
    confirmLabel: t(group?.is_archived ? "groups.restore" : "groups.archive"),
    cancelLabel: t("groups.cancel"), variant: group?.is_archived ? "default" : "danger",
  };
  const disabled = busy || Boolean(editor) || Boolean(confirmation);
  return <div className={styles.page}>
    <header className={styles.header}>
      <h1>{t("groups.title")}</h1>
      <Button variant="primary" disabled={disabled || !workspace}
        onClick={() => openEditor("create", { name: "", description: "" })}>{t("groups.create")}</Button>
    </header>
    {workspaceLoading && <p role="status">{t("groups.loading")}</p>}
    {workspaceError && <div className={styles.error} role="alert">
      {t(`groups.errors.${getGroupErrorKey(workspaceError)}`)}
      <Button disabled={disabled} onClick={refresh}>{t("groups.retry")}</Button>
    </div>}
    {workspace && <div className={styles.layout}>
      <aside className={`${styles.card} ${styles.stack}`}>
        <div className={styles.actions}>
          <Button disabled={disabled} variant={showArchived ? "secondary" : "primary"} aria-pressed={!showArchived}
            onClick={() => toggleGroupFilter(false)}>{t("groups.active")}</Button>
          <Button disabled={disabled} variant={showArchived ? "primary" : "secondary"} aria-pressed={showArchived}
            onClick={() => toggleGroupFilter(true)}>{t("groups.archived")}</Button>
        </div>
        <GroupPagedList key={String(showArchived)} items={visibleGroups} disabled={disabled} empty={t("groups.noGroups")}
          renderItem={(item) => <li key={item.id}>
            <Button disabled={disabled} className={`${styles.groupButton} ${item.id === groupId ? styles.selected : ""}`}
              aria-pressed={item.id === groupId} onClick={() => setGroupId(item.id)}>{item.name}</Button>
          </li>} />
      </aside>
      <div className={styles.stack}>
        {editor && <GroupEditor editor={editor} today={today} students={workspace.students} onChange={updateDraft}
          onSubmit={submit} onCancel={closeEditor} busy={busy} error={error} />}
        {!groupId && !editor && <p className={styles.muted}>{t("groups.selectGroup")}</p>}
        {groupId && detailLoading && <p role="status">{t("groups.loading")}</p>}
        {groupId && (detailError || !group) && <div className={styles.error} role="alert">
          {t(`groups.errors.${detailError ? getGroupErrorKey(detailError) : "notFound"}`)}
          <Button disabled={disabled} onClick={refresh}>{t("groups.retry")}</Button>
        </div>}
        {group && detail && <GroupDetail key={groupId} group={group} detail={detail} today={today} disabled={disabled}
          onEdit={() => openEditor("edit", { name: group.name, description: group.description ?? "" })}
          onArchive={() => setConfirmation("archive")}
          onJoin={() => openEditor("join", { studentId: "", effectiveFrom: today, join: true })}
          onLeave={(membership, studentName) => openEditor("leave", {
            studentId: membership.student_id, studentName,
            membershipFrom: membership.effective_from, membershipTo: membership.effective_to,
            effectiveFrom: membership.effective_from > today ? membership.effective_from : today, join: false,
          })}
          onChangeEnd={(membership, studentName) => openEditor("changeEnd", {
            membershipId: membership.id, studentName,
            membershipFrom: membership.effective_from, membershipTo: membership.effective_to,
            effectiveFrom: membership.effective_to, cancelEnd: false,
          })}
          onRate={openRate} />}
      </div>
    </div>}
    <ConfirmDialog open={Boolean(confirmation) && !guard.isPromptOpen} {...confirmationOptions}
      onCancel={() => setConfirmation(null)}
      onConfirm={() => {
        if (confirmation === "discard") { resetEditor(); setConfirmation(null); }
        else void archive();
      }} />
    <UnsavedChangesDialog open={guard.isPromptOpen} onStay={guard.stay} onLeave={guard.leave}
      title={discardOptions.title} description={discardOptions.description}
      stayLabel={discardOptions.cancelLabel} leaveLabel={discardOptions.confirmLabel} />
  </div>;
}
