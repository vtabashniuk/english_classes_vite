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

test("payment account and instruction UI translation keys exist in every supported locale", () => {
  const settings = read("../src/pages/TeacherSettings/TeacherSettings.jsx");
  const keys = new Set(
    [...(ui + settings).matchAll(/\bt\("(accountManagement|paymentInstructions)\.([^"]+)"\)/g)]
      .map(([, namespace, key]) => namespace + "." + key),
  );
  // The form field labels use a dynamic translation key.
  for (const key of ["publicName", "recipient", "iban", "bank", "purpose", "paymentUrl", "qrImageUrl"]) {
    keys.add("paymentInstructions." + key);
  }
  assert.ok(keys.has("accountManagement.discard"));
  for (const locale of ["ua", "en", "ru"]) {
    const dictionary = JSON.parse(read(`../src/locales/${locale}/translation.json`));
    for (const fullKey of keys) {
      const [namespace, key] = fullKey.split(".");
      const value = dictionary[namespace]?.[key];
      assert.ok(typeof value === "string" && value.trim() && value !== fullKey,
        `${locale}: missing translation for ${fullKey}`);
    }
  }
});

test("saving payment instructions uses the shared success toast instead of persistent inline notice", () => {
  assert.match(ui, /const toast = useToast\(\)/);
  assert.match(ui, /toast\.success\(t\("paymentInstructions\.saved"\)\)/);
  assert.doesNotMatch(ui, /setNotice|styles\.notice/);
  assert.doesNotMatch(read("../src/features/finance/components/TeacherPaymentInstructionsSection.module.css"), /\.notice\s*\{/);
});

test("payment account and instruction actions use shared button variants", () => {
  const settings = read("../src/pages/TeacherSettings/TeacherSettings.jsx");
  const accountActions = settings.slice(
    settings.indexOf('<div className={styles.accountActions}>'),
    settings.indexOf('</div>', settings.indexOf('<div className={styles.accountActions}>')),
  );
  assert.match(settings, /import Button from "\.\.\/\.\.\/components\/common\/ui\/Button\/Button"/);
  assert.match(accountActions, /<Button type="button" variant="primary"/);
  assert.match(accountActions, /<Button type="button" variant="secondary"/);
  assert.match(accountActions, /variant=\{account\.is_active \? "warning" : "success"\}/);
  assert.doesNotMatch(accountActions, /<button\b/);
  assert.match(ui, /<Button type="button" variant="secondary"/);
  assert.match(ui, /<Button type="submit" variant="primary"/);
  assert.doesNotMatch(read("../src/pages/TeacherSettings/TeacherSettings.module.css"), /\.accountActions button/);
  assert.doesNotMatch(read("../src/features/finance/components/TeacherPaymentInstructionsSection.module.css"), /\.form button/);
});

test("discard and save are adjacent in the form footer after all payment instruction fields", () => {
  const start = ui.indexOf('<div className={styles.formActions}>');
  const end = ui.indexOf('</div>', start);
  assert.ok(start > ui.indexOf('paymentInstructions.qrHelp'));
  assert.ok(end > start);
  const actions = ui.slice(start, end);
  const discard = actions.indexOf('t("accountManagement.discard")');
  const save = actions.indexOf('t("paymentInstructions.save")');
  assert.ok(discard >= 0 && save > discard);
  assert.match(actions, /\{dirty && \(/);
  assert.match(actions, /<Button type="button" variant="secondary" disabled=\{saving\}/);
  assert.match(actions, /<Button type="submit" variant="primary" disabled=\{saving \|\| \(!dirty && Boolean\(linkedRow\)\)\}/);
  assert.ok(!ui.slice(0, start).includes('t("accountManagement.discard")'));
});
