# Gate S0.7 — Frontend III-A.1: acceptance corrections

Base: III-A Groups package on branch `feature/group-lessons-s07`, original commit `710b8bc`. Apply this overlay **after** the III-A package. The user's original 18 browser checks passed; the two acceptance gaps below must be closed before proceeding to group lesson UI.

## Student details (teacher)

- A separate read-only Groups and group rates card lists current, future and historical memberships, including archived groups. This does not replace the individual tariff or calculate charges.
- Applicable group standard and alternative per-person rates are shown as of the teacher's local date, or the membership's start date if future. Expired memberships and archived groups are shown as history without a currently applicable rate. Future tariff versions remain visible in group rate history.
- The existing personal tariff and entry field explicitly say individual lesson rate.
- Reuses group pagination, date intervals, effective statuses, money formatting and rate-tier rendering. RLS still scopes group reads to the owning teacher; no new table privileges.
- No changes to finance settlement, payments, individual lessons, or student portal routes.

## Pending membership end

Additive migration `20261231170000_group_membership_end_correction.sql` defines `correct_group_membership_end(uuid,date,date)` independently of the existing join/leave RPC. The old scheduled end must still be strictly future and nonempty. A new end may be earlier or later, not before today or the start date; null cancels the scheduled end. End dates remain exclusive. A no-op does not emit a notification. Uses existing teacher advisory lock, group ownership and student relationship checks, a stale-date precondition and membership exclusion constraint. Updates the same membership row and refreshes only not-started scheduled rosters with existing roster/reservation logic; any conflict rolls back the transaction. Existing ended memberships require a distinct new join, not a rewrite. Successful changes notify the student.

## Verification

- JavaScript suite: 200 tests (including eight new tests), PASS in authoring workspace.
- Architecture check: PASS.
- New SQL pgTAP fixture: 27 assertions, including RPC privileges, extension/cancellation, same ID, no-op, stale date, reservation restoration, overlapping future rejoin, effective end, other teacher and student rejection. Fixture is for disposable local/CI DB only; actual execution not verified here.
- Installation must run lint/build and linked migration dry-run on the user's Mac. Inspect the dry-run before applying the single new migration. No database write or deployment has been performed by the author.
- After application: verify student card for the two S07 Test students (current/future membership, individual versus group tariff, tier for one present); change scheduled end 07.01.2027 to 07.05.2027, re-open and cancel, verify same membership row and prior history. Verify existing ended membership cannot be corrected, archived group cannot be edited until restored, second teacher cannot access another teacher's group. Regression: personal tariff, payment form, localization and mobile.
- Do not merge or release S0.7 until the later frontend stages and acceptance checks are complete.
