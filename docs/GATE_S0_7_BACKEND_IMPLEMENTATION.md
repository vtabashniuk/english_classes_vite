# Gate S0.7 — Backend Implementation Candidate

Дата: 27.12.2026. Baseline: `main` / `8bfe6ce4cc8a6bae6f9bf6357191632caecd5890`.

**Стан:** Прохід I затверджений; реалізація Проходу II підготовлена для локального приймання. PostgreSQL/pgTAP, lint/build та реальна міграція не виконувалися тут (немає локального PostgreSQL, Docker, Supabase CLI та встановлених npm-залежностей). Пакет не є дозволом на Production deployment. UI не змінений, тому не створювати групові дані на чинній Production до погодження frontend-сумісності.

## 1. Що встановлюється

| Міграція | Контракт |
|---|---|
| 20261227230000_group_lessons_foundation | D01/D02: 9 нових таблиць, типи individual/group, FK, датовані ranges, participants, reservations, group charge attribution, immutable history, RLS |
| 20261227231000_group_lessons_scheduling | D02–D05: групи, членство, rate versions/tiers, create/move, participant opt-out та snapshot, teacher/student DTO |
| 20261227232000_group_lessons_settlement | D03/D04/D06: preview, finalize/correct з expected revision/editVersion + UUID request, ledger roots/reversals, cancel/archive, історія фінансів |
| 20261227233000_group_lessons_integration | D08/D09: recurring engine, власні group rules, worker, legacy RPC guard, pause/inactive sync, group outcome reminder, індивідуальні завдання |
| 20261227234000_group_lessons_finance_policy | D07: reference tariff та coverage за upcoming individual/group, узгодження з чинними balances/financial access |

Перші 75 міграцій не змінено. Порядок нових 5 міграцій є частиною контракту: enum notification_type додається у першій та використовується після її COMMIT. Зберегти одну таблицю student_finance_transactions і чинний payment/FX/tax pipeline. Backup V2 scripts перевіряють 9 нових критичних TABLE DATA тільки для backup після додавання group schema; старі архіви залишаються сумісними з verifier.

## 2. API контракт для наступного проходу

Створення/редагування доступне лише активному teacher власної групи. Teacher читає власні group таблиці через RLS, group detail повертає parent + roster + current settlement revision/items. Student не читає raw roster, membership, rate history або чужі reviews. Усі назви в SQL — snake_case; об'єкти JSON — ключі, визначені в RPC, не власні припущення UI.

| RPC | Призначення / результат |
|---|---|
| create_lesson_group(p_name,p_description) | UUID групи, можливий пустий склад |
| update_lesson_group(p_group_id,p_name,p_description) | редагування метаданих |
| set_group_membership(p_group_id,p_student_id,p_effective_from,p_join) | UUID membership; дата за teacher timezone; leave exclusive |
| set_group_rate(p_group_id,p_effective_from,p_currency,p_standard_minor,p_tiers) | UUID effective rate version; p_tiers object `{"1":1200}`, всі суми у minor units |
| create_group_lesson(p_group_id,p_lesson_date,p_start_time,p_meeting_url) | UUID одного concrete lesson |
| move_group_lesson(p_lesson_id,p_lesson_date,p_start_time,p_meeting_url) | future parent move, збереження/оновлення pricing_date за чинною політикою |
| create_group_recurring_series(p_group_id,p_weekday,p_start_time,p_valid_from,p_valid_until,p_meeting_url,p_interval_weeks) | рядок recurring_lesson_id, created_count, existing_count, conflict_count, past_count |
| cancel_group_recurring_future(p_lesson_id,p_reason) | кількість скасованих future occurrences |
| edit_group_recurring_future(p_lesson_id,p_weekday,p_start_time,p_interval_weeks,p_valid_until,p_meeting_url) | нова серія та materialization counters |
| list_teacher_projected_group_lessons(p_from,p_until) | projected non-materialized group slots, max 31 days |
| get_teacher_group_lesson_detail(p_lesson_id) | JSON lesson, participants, settlement, settlementItems |
| list_my_group_lessons(p_from,p_until) | student DTO тільки власних occurrences; link gated; standard estimate та finalized own amount |
| opt_out_group_lesson(p_lesson_id,p_reason) | excused_early/excused_late; teacher cancellation-window snapshot |
| preview_group_settlement(p_lesson_id,p_result,p_attendance) | JSON lessonId, revision, editVersion, currency, items, totalMinor |
| finalize_group_settlement(p_lesson_id,p_expected_revision,p_expected_edit_version,p_request_key,p_result,p_attendance,p_reason) | UUID immutable revision; новий request_key для кожної нової дії, той самий для retry; причина потрібна для correction |
| cancel_group_lesson(p_lesson_id,p_request_key,p_reason) | UUID zero-charge cancelled revision; повтор скасування з тим самим key |
| set_lesson_group_archived(p_group_id,p_archived) | archive future cancellation/series stop, restore без автоматичного перезапуску |
| set_student_group_finance_reference(p_student_id,p_group_id) | explicit reference group; NULL повертає default policy |
| get_group_aware_finance_summary(p_student_id) | referenceKind/referenceGroupId/referenceMissing, reference price, coverage, raw currency balances, hasCurrencyDebt |

Після отримання preview клієнт передає **обидва** version values. JSON attendance array має рівно один item на кожного учасника lesson (включно з already excused/paused/withdrawn). Для expected participants викладач визначає present або absent; explicit opt-outs не переписуються. Належність учасника до lesson перевіряє сервер. Приклад:

```json
[
  {"participantId":"<uuid-1>","status":"present"},
  {"participantId":"<uuid-2>","status":"absent","compensationMinor":600,"reason":"Ручна компенсація"}
]
```

p_result = completed/missed після ends_at або cancelled з причиною; для cancelled передається `[]`. Correction — новий finalize того самого lesson з поточними versions і причиною; не редагування старого ledger. UI не розраховує фінальну суму самостійно. Нульові результати не створюють ledger entries. Збережено одну активну teacher-student relation; projected teacher recurring locks додатково захищають спільний учнівський календар у межах поточної моделі одного викладача. У разі майбутнього переходу до multi-teacher потрібні окремі projected student-pattern constraints.

Group notifications використовують enum group_lesson_event та ключі notifications.group.*, їх UA/RU/EN ресурси додає Прохід III. Не показувати raw locale keys. UI групових даних ще відсутній. У frontend перейти на scoped student group DTO; не відкривати raw group tables студенту. Teacher group pricing fields містяться у detail DTO; загальний календар використовує discriminator та group_id.

## 3. Перевірки

У середовищі пакування:
- `node scripts/check-release-hygiene.mjs` — PASS;
- `node scripts/check-architecture.mjs` — PASS;
- `node --test tests/*.test.js scripts/tests/*.test.mjs` — 178/178 PASS (170 legacy + 8 нових source-contract tests);
- `bash -n scripts/backup-full-db.sh`, `bash -n scripts/verify-full-backup.sh` — PASS;
- `git diff --check` — PASS.

Новий pgTAP файл `20_group_lessons_regression.sql`: 79 assertions, заплановано (не виконано тут). Його сценарії: tenant isolation, teacher/student/anon, RLS/ACL, одного parent для двох учнів, overlap, rate snapshot, both present 18 EUR, one present 12 EUR, manual 6 EUR compensation, idempotency, stale revision, append-only corrections, recurring, cancellation, reference choice, opt-out, future rate update, move, outcome automation, immutable history і deferred FK. SQL suite до змін мав 523 assertions у 19 файлах; очікуваний загальний план — 602 assertions у 20 файлах. Реальні результати рахує pgTAP після запуску.

Потрібне додаткове приймання за matrix затвердженої специфікації (не все покрито одним SQL fixture): concurrent transactions / duplicate finalize / overlap між різними sessions, відкат при помилці одного учасника, pause/resume/inactive з projected horizon, target_date_tariff і keep_original, mixed currencies та missing FX/financial blocking і recovery, реальні платежі/коригування/transfer/tax, assignment due/reminder, notification recipients, перевірка DR Restore. Source-contract tests не є SQL validation. Будь-який SQL error, FAIL, старий regression FAIL або хибний баланс — blocker Проходу II; не переходити до III до розбору. Схема була розроблена без виконання на PostgreSQL, тому можливі синтаксичні та runtime помилки, які треба виявити локально.

## 4. Один локальний контрольний прохід

На чистому main виконати:
```bash
git fetch origin
git status --short --branch
git log -1 --oneline HEAD
git log -1 --oneline origin/main
```
Очікується `8bfe6ce` і чисте робоче дерево; інакше STOP і повідомити про відмінності.
```bash
git switch -c feature/group-lessons-s07
unzip -l ~/Downloads/CRM_S0_7_Backend_8bfe6ce.zip
unzip -o ~/Downloads/CRM_S0_7_Backend_8bfe6ce.zip -d "$PWD"
git status --short
git diff --check
node scripts/check-release-hygiene.mjs
npm run check:architecture
node --test tests/*.test.js scripts/tests/*.test.mjs
npm run lint
npm run build
```
Працювати лише з локальним Docker/Supabase, не linked Cloud. Перевірити `npx supabase status` і локальні URL. Якщо local DB містить важливі незбережені дані, **не reset** без backup / згоди; використати чисте ізольоване локальне середовище.
```bash
npx supabase start
npx supabase db reset --local
npx supabase test db --local
```
`db reset --local` видаляє дані саме локальної БД; виконувати тільки у disposable local environment. Не використовувати `--linked`, `db push`, Production secrets або service keys. Якщо команда помилиться, зупинитись на першому SQL error та повернути повний текст. Після зеленого локального проходу окремо погодити CI і коміт. Production deployment і DR backup нового schema — лише після загального приймання Gate S0.7.

## 5. Межі

Пакет не змінює `src/`, не встановлює залежності, не редагує старі SQL migrations, не виконує Cloud DDL, не запускає release, не вмикає новий cron. Existing recurring/automation cron використовує оновлені server functions після migration. Не створює group-level wallets, synthetic students, payments або per-person discounted tariffs. Optional templates відкладені за D09. Зараз backend candidate, не засвідчене acceptance. Окреме UI/service compatibility та privacy приймання — у Проході III/IV.
