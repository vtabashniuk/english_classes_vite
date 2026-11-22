import test from "node:test";
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const read = (path) => readFileSync(new URL(path, import.meta.url), "utf8");
const sql = read("../supabase/migrations/20261122150000_payment_accounts_management.sql");
const api = read("../src/features/finance/api/paymentInstructionsApi.js");
const finance = read("../src/features/finance/api/financeApi.js");
const ui = read("../src/features/finance/components/TeacherPaymentInstructionsSection.jsx");
const student = read("../src/pages/StudentBalance/StudentBalance.jsx");

test("one published instruction per account, not currency", () => {
  assert.match(sql, /unique \(payment_account_id\)/);
  assert.match(sql, /foreign key \(payment_account_id, teacher_id, currency\)/);
  assert.match(api, /onConflict: "payment_account_id"/);
  assert.doesNotMatch(api, /onConflict: "teacher_id,currency"/);
});
test("legacy rows preserved and hidden pending teacher-selected linkage", () => {
  assert.match(sql, /legacy_was_published = is_published/);
  assert.match(ui, /selectLegacy/);
  assert.match(api, /\.is\("payment_account_id", null\)/);
});
test("students only see published active PE bank accounts", () => {
  assert.match(sql, /a\.is_active = true/);
  assert.match(sql, /a\.owner_type = 'pe'/);
  assert.match(sql, /a\.account_type = 'bank_account'/);
  assert.match(student, /key=\{item.id\}/);
});
test("accounts are individually renamed archived and restored without classification mutation", () => {
  assert.match(sql, /manage_my_payment_account/);
  assert.match(finance, /managePaymentAccount/);
  assert.match(finance, /\.select\("id, name, provider, account_type, owner_type, currency, is_active"\)/);
  assert.doesNotMatch(sql, /(?:update|delete from|truncate)\s+public\.(?:payments|student_finance_transactions|payment_tax_accruals)\b/i);
});
