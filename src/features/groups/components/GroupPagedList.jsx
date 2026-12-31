import { useState } from "react";
import { useTranslation } from "react-i18next";
import PaginationControls from "../../../shared/pagination/PaginationControls";
import { getPageCount, getPageRange, DEFAULT_HISTORY_PAGE_SIZE } from "../../../shared/pagination/pagination";
import styles from "./Groups.module.css";

export default function GroupPagedList({ items, renderItem, empty, pageSize = DEFAULT_HISTORY_PAGE_SIZE, disabled }) {
  const { t } = useTranslation();
  const [storedPage, setPage] = useState(0);
  const count = getPageCount(items.length, pageSize);
  const page = Math.min(storedPage, count - 1);
  const { offset, limit } = getPageRange(page, pageSize);
  if (!items.length) return <p className={styles.muted}>{empty}</p>;
  return <>
    <ul className={styles.groupList}>{items.slice(offset, offset + limit).map(renderItem)}</ul>
    {count > 1 && <PaginationControls page={page} pageSize={pageSize} total={items.length}
      disabled={disabled} onPageChange={setPage} previousLabel={t("groups.previous")}
      nextLabel={t("groups.next")} summary={t("groups.page", { page: page + 1, count })} />}
  </>;
}
