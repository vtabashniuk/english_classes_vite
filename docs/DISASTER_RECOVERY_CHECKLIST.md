# Disaster Recovery Checklist — Gate S0

2026-12-07 | Evidence ledger and acceptance checklist. PASS means only the stated scope passed. Do not mark unchecked items as complete without evidence. Companion [runbook](DISASTER_RECOVERY_RUNBOOK.md) and [inventory](PRODUCTION_CONFIGURATION_INVENTORY.md).

## 1. Evidence already reported

- [x] Earlier dump restored public/auth; historical baseline 42 public tables, 12 views, 358 functions, 57 RLS policies, 22 public triggers, 90 FKs, 8 Auth users, 10 identities, 8 profiles, 74 migrations (not necessarily current V2 counts).
- [x] Earlier Auth/profile links and principal table checksums/ACL checked; test login/logout and protected routes checked.
- [x] crm_private omission identified; selective structure recovery reported complete without copying live invitation data; functional recheck reported PASS in prior stage summary.
- [x] Test teacher and settings created; teacher dashboard/schedule/finance/settings opened.
- [x] resolve-payment-tax and refresh-finance-fx-rates deployed to test; unauthenticated calls returned 401 (not proof of authorized behavior).
- [x] V2 backup generated 2026-12-06; independent verifier 13 files/12 checksums and inventories reported PASS; 4 negative checks reported PASS; 166/166 JS tests, lint, architecture, build, script syntax reported PASS.
- [x] Vercel and planned Supabase Auth configuration inventory completed.
- [x] ZIP static review: 5 expected files, 1385 script lines; no hardcoded credential values identified.
- [ ] Full V2 restore into clean isolated target. Not established by verifier or earlier restore.

Historical PASS entries rely on user-provided results/prior stage summaries; this document does not represent rerunning those tests. invite-student deployment and authorized workflows need evidence; do not infer completion.

## 2. Recovery gates (for each drill/incident)

### A — Preflight
- [ ] Select trusted backup and record exact directory/date/checksum; verifier PASS. Stop on FAIL.
- [ ] Confirm target project ref, session connection and test-only credential file. No Production writes, no CLI relink, no real user invitations.
- [ ] Isolate frontend, Auth signup, outbound services and cron; protect restored personal data. Approve target-specific plan and existing data disposition.
- [ ] Verify source code availability including lockfile, migration files and matching Edge Functions; secure access to required secrets and provider accounts.

### B — Database
- [ ] Review managed schema compatibility, extension versions and archive TOC; approve selective restore lists and dependencies.
- [ ] Restore schema/data/post-data without unexpected errors; reconcile FK, triggers, sequences, counts/checksums and Auth/profile links.
- [ ] Verify crm_private structure, indexes, constraints; real recovery restores data with expiry/replay review, drill omits live invitations.
- [ ] Reconcile migration history (version set, count, fingerprint); no blind migration rerun.
- [ ] Reconstruct owners, effective ACL, default privileges, policies, SECURITY DEFINER settings, managed service privileges and API exposure; no direct private schema access for client roles.
- [ ] Positive/negative RLS tests with two teachers, students and anon; no unauthorized cross-tenant read/write.

### C — Infrastructure and Auth
- [ ] Storage inventory reconciled, empty scope confirmed (or separately supported object restoration completed).
- [ ] Auth URL/provider/security settings applied to target; hook function and execution permissions checked; hook activated BEFORE opening signup.
- [ ] Unauthorized signup denied and controlled email/Google admission allowed; no real invitations.
- [ ] Email login/logout, reset/password change and mail delivery checked with controlled recipients; Google OAuth callback and login checked in isolated client.
- [ ] Session re-login plan and MFA factors/enforcement/recovery checked if applicable; no assumption of old JWT portability.
- [ ] Edge Function sources/settings matched; target secrets and APP_URL configured; deploy with explicit target ref. Unauthenticated and authorized positive/negative calls pass for all three functions.
- [ ] Cron restored with correct schedule/timezone/roles; jobs initially inactive, controlled behavior proven before enabling.

### D — Frontend / end-to-end
- [ ] Correct Git revision compatible with restored DB, Node runtime, npm ci/build, routing and environment verified. No service credentials in client.
- [ ] Network shows only target requests. Preview/Production isolation verified or Preview excluded from drill.
- [ ] Teacher/student dashboards, lessons/schedule, finance, payments, settings, materials/assignments, notifications and invitation RPC checked.
- [ ] Controlled learner without teacher handled appropriately; existing TEACHER_NOT_FOUND UX issue recorded if still present.
- [ ] Record elapsed time, recovery point, errors, data loss estimate and outstanding gaps. Owner approval before live cutover. No live cutover in Gate S0 drill.

## 3. Findings and disposition

| ID | Finding | Priority / disposition |
|---|---|---|
| DR-01 | Preview variables scoped to Production and Preview; actual Preview backend not independently confirmed | High; do not use Preview for tests until isolated |
| DR-02 | Node range >=22.12.0 can auto-upgrade; actual historical build Node version unknown | Medium; pin/align after review |
| DR-03 | npm unknown cache-dir warning | Low; investigate later |
| DR-04 | Main JS chunk 632.45 kB (170.75 gzip) exceeds warning threshold | Low; optimize later |
| DR-05 | Built-in SMTP, 2 emails/hour, delivery limitations | High; controlled delivery proof and custom SMTP before scaling |
| DR-06 | CAPTCHA, secure password change, security emails and leaked-password check disabled; additional password requirements not selected | Medium; separate security review, plan limits apply |
| DR-07 | V2 does not restore ACL/ownership automatically, complete roles or external configuration | High; mandatory effective security validation |
| DR-08 | Storage must remain empty and cron commands allowlisted; no object-byte backup | High if scope expands; fail closed as implemented |
| DR-09 | No shared snapshot across all files, no signed manifest or encryption by script, secret recoverability not verified | High; secure off-device copy and recovery evidence |
| DR-10 | Full V2 restore not yet executed; matching deployed Edge source not verified | High; require fresh isolated rehearsal for full DR claim |

DR-07–10 are proposed additional findings from static review; priorities subject to owner review. Documentation completion is not acceptance of residual risks. Do not declare full DR readiness until gates pass or explicitly record narrowed scope and owner acceptance.

## 4. Gate S0 repository closeout

- [ ] Review and install the three Markdown documents; ensure no existing files overwritten.
- [ ] Gate 87: identify temporary artifacts, including scripts/backup-full-db.sh.before-crm-private; inspect before removing, retain backup archives. No automatic test project deletion; retain environment until remaining recovery tests are decided.
- [ ] Gate 88: review git status/diff, check secrets and intended files; rerun relevant tests, lint, architecture, build, zsh syntax and offline verifier as needed. Use explicit staging paths, not git add .; verify staged diff. Commit/push only feature branch after approval. Push may trigger Preview build; no merge/deploy to Production without separate approval.
- [ ] Final decision: documentation and Backup V2 implementation may be accepted independently; full recovery readiness remains open until evidence above supports it. Record any deferrals, owners, RPO/RTO targets and next rehearsal.
