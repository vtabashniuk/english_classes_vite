# Gate S0.6.4 — Multi-account and multi-currency payment management

## Included
- Unlimited PE bank accounts, personal cards, and personal cash ledgers across UAH/USD/EUR (existing account creation RPC supports multiple names per teacher).
- Teacher can rename/archive/restore an account; account identity and tax classification are unchanged.
- Student payment details are one row per active PE bank account, published independently.
- Legacy per-currency instructions retained, unpublished, and manually linked by teacher.
- Student UI shows the public label and currency for each published account.

## Deployment warning: coordinated migration + frontend
The migration changes the old `(teacher_id,currency)` conflict target. It must be released together with updated API/frontend. Legacy published instructions are intentionally hidden until teacher manually attaches them to their matching PE account and republishes.

## Before cloud migration
- Confirm code and live schema match the supplied Git archive; `git apply --check` and tests.
- Verify SQL against a **disposable/sanitized test DB**, ideally run pgTAP RLS tests; static source checks are not SQL integration tests.
- Audit existing published instructions, plan re-linking for each teacher. Coordinate brief maintenance window or avoid concurrent old-client writes.
- Back up DB and verify rollback/recovery. Do not run local-only pgTAP on cloud.

## Acceptance checklist
- [ ] Two UAH PE accounts and EUR+USD PE accounts can coexist and be published independently.
- [ ] Personal UAH cards (two), personal EUR card and UAH/EUR cash ledgers can coexist, remain student-hidden.
- [ ] Renaming/archive/restore affect only the chosen account; historical payment/account references survive.
- [ ] Archived PE instructions invisible immediately; restored account respects its existing publish flag.
- [ ] Student from a different teacher cannot read account instructions; inactive student/relationship gets none.
- [ ] Legacy published rows survive intact and can be linked manually without overwriting accounts.
- [ ] No balance, historical income, FX or tax recalculation.
- [ ] Full JS tests, architecture checks, lint/build, SQL/RLS tests and manual teacher/student browser checks.
