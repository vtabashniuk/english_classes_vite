# CRM для онлайн-уроків — Gate S0.7 Group Lessons
## Прохід I: актуалізація концепції, аудит архітектури та затверджена технічна специфікація

**Дата:** 27.12.2026 (Europe/Kyiv)
**Baseline:** main `8bfe6ce4cc8a6bae6f9bf6357191632caecd5890`, PR #12 (final acceptance docs S0.6.4)
**Статус:** Прохід I завершено. Доменну модель та рішення D01–D09 **затверджено власником 27.12.2026 без змін**. Прохід II дозволено розпочати; Production не авторизовано.
**Режим аудиту:** read-only. У Проході I код, SQL-міграції, Git, Supabase Cloud і Vercel не змінювалися.

## 1. Резюме і висновок аудиту

CRM не потребує перебудови з нуля. Серверна архітектура PostgreSQL/RLS/RPC, календарна інфраструктура та append-only ledger є правильною основою. Групові заняття, проте, не є лише UI-доповненням: нинішній контракт «один урок — один учень — одне кореневе списання» потрібно розширити до «одна календарна подія — багато учасників — незалежний розрахунок з кожним учнем». Пропонується зберегти `lessons` як спільну сутність календаря, відокремити групові правила від індивідуальних та додати участь, версії тарифів і ревізії фінансового підсумку.

### 1.1. Вхідні докази та контроль baseline

| Перевірка | Результат |
|---|---|
| SHA у коментарі Git archive | 8bfe6ce4cc8a6bae6f9bf6357191632caecd5890 |
| SHA-256 ZIP | d9b7e4e8a4deea7ba2b77b3ba553d8b00d4af97ed96d15e7a3d7febe00b3c0c9 |
| Git HEAD = origin/main, чисте дерево | За наданим власником термінальним виводом |
| ZIP integrity / release archive validator | PASS; 553 записи, включно з каталогами; 421 файл |
| Незмінність розпакованих файлів | 421/421 SHA-256 збігаються з вмістом ZIP |
| Архітектурний контроль | PASS: немає прямого Supabase client access з UI |
| JS-тести tests/*.test.js + scripts/tests/*.test.mjs | 170/170 PASS; Node 24.24.0 |
| Міграції | 75; остання 20261122150000_payment_accounts_management.sql |
| pgTAP | 19 файлів, сума статичних plan() = 523 assertions; не виконувались незалежно |
| ESLint, Vite build, npm audit | Не виконувалися незалежно в цьому проході: залежності не встановлені, npm registry не є доступним каналом цього робочого середовища |
| Docker, psql, Supabase CLI | Не знайдені в середовищі аудиту; не означає FAIL SQL |
| Production schema / HTTP / browser | Не перевірялися; попереднє приймання за протоколом S0.6.4 і доказами власника |
| GitHub CI PR #12 | Успіх повідомив власник; live logs не перевірялися |

Виконані незалежно команди: `node scripts/check-release-archive.mjs ../upload/CRM_Gate_S0.7_Baseline_8bfe6ce.zip`, `node scripts/check-architecture.mjs`, `node --test tests/*.test.js scripts/tests/*.test.mjs`. Архів не містить Git history; SHA з його коментаря не є криптографічним доказом віддаленого стану без Git.

Використані джерела: актуальний ZIP, `docs/ARCHITECTURE.md`, `docs/GATE_S0_6_4_FINAL_ACCEPTANCE_2026-12-27.md`, `docs/DR_V2_FINAL_ACCEPTANCE_2026-12-27.md`, попередній [CRM_Interim_Audit_2026-12-27.md](https://chatgpt.com/library?file_id=libfile_513a8c1e9490819190ee2adccaef099d&account_id=personal), раніше зафіксовані рішення щодо групових уроків (20–21.11.2026).

## 2. Концепція: підтверджені бізнес-рішення

1. Група є самостійною сутністю викладача, має власний склад та незалежну конфігурацію тарифів.
2. Шаблони в «Налаштування → Фінанси» можливі, але не нав'язуються групам і не замінюють їх тарифів.
3. Однакові тарифні умови для всіх учасників однієї групи; окремі постійні пільгові тарифи конкретному учневі в цій групі не передбачені.
4. Залежність ціни від кількості **фактично присутніх** — опція кожної групи, не глобальне правило.
5. Версії тарифів повинні зберігатися; завершений урок і ledger не перераховуються через зміну майбутнього тарифу.
6. Завчасна відмова від участі не спричиняє списання. Пізня відмова/неявка може мати фінансовий наслідок, але спеціально уточнене правило групових уроків: компенсація за неявку — **необов'язкова, ручне рішення викладача**. Стандартна частка відсутнього автоматично не списується. Це уточнення має пріоритет над початковою загальною аналогією з індивідуальними уроками.
7. Погоджений приклад GL-FIN-01: UAH, один присутній платить 550 грн, відсутній без компенсації — 0 грн, разом 550 грн. Приклади конфігурацій: 850 грн за двох (425 кожному), 550 грн за одного при альтернативному тарифі; 18 EUR за двох (9 кожному), 12 EUR за одного при альтернативному тарифі. Ручна компенсація 300 грн / 6 EUR є прикладом, не обов'язковим розміром.

Деталізація D01–D09 (архітектурний контракт, поведінка без альтернативного тарифу, часткова присутність, ручне підтвердження, усі відсутні, межі автоматизації і завдань, метрика боргу для group-only та mixed) погоджена власником 27.12.2026. Точні SQL-імена, сигнатури і технічний спосіб забезпечення інваріантів уточнюються під час реалізації без зміни затверджених бізнес-правил.

## 3. Архітектурний аудит: фактичні контракти та точки впливу

Поточний стек: React 19 / React Router 7 / Vite 8 → feature API → shared Supabase client (public anon key) → Supabase Auth, PostgreSQL RLS/RPC/triggers, Edge Functions. Міграції є джерелом істини; історичні визначення можуть бути замінені пізнішими міграціями.

| ID / пріоритет | Підтверджений контракт у коді | Ризик для S0.7 / необхідне рішення |
|---|---|---|
| A01 / P0 | `20260928161021_remote_schema.sql`: `lessons.student_id` та `recurring_lessons.student_id` NOT NULL; `lessons_teacher_no_overlap` та `lessons_student_no_overlap` — GiST exclusion для всіх нескасованих рядків. | Неможливо створити паралельні уроки для учасників. Один спільний lesson, новий discriminant та учасники; учительський exclusion зберегти. Окремий exclusion зайнятості учня для індивідуального й групового відвідування. |
| A02 / P0 | `20260928162000_teacher_student_relationship.sql`: PK (teacher_id,student_id), один активний викладач на учня. `20260928162100...` та `20260928162200...`: teacher-scoped RLS, зміни через RPC. | Будь-яке membership/attendance повинно мати FK до дозволеного зв'язку, перевіряти активність і належність групи; не розширювати SaaS-модель multi-teacher у цьому Gate. |
| A03 / P0 | `20260928190000_finance_core.sql`: ledger signed minor units, FK lesson_id, shape constraint, унікальний root lesson_charge за lesson_id; UPDATE/DELETE заборонено. `20261004100000_lesson_charge_business_timestamp.sql`: helper з одним root і ланцюгом reversal. | Просте зняття UNIQUE без зміни helper створить ризик неправильного списання. Зберегти root за індивідуальним уроком; для групи root за participation+ревізією, сильні FK, атомарна ідемпотентна settlement. |
| A04 / P0 | `20260928235500_teacher_tax_profiles_and_lesson_price_snapshots.sql`: pricing_date, price_rate_id та snapshots індивідуального тарифу; `20261003212000_recurring_series_policies_and_horizon.sql`: keep_original / target_date_tariff. `20261002070000_manual_payment_corrections.sql`: whole amount індивідуального тарифу. | Не застосовувати student_lesson_rates до групового заняття. Потрібні власні версії, валюта, per-person та альтернативи, цілі minor units, явно узгоджена політика перенесення і фіксації. |
| A05 / P0 | `20260930070000_started_cancellation_auto_resolution.sql`: `set_lesson_outcome` та `process_lesson_outcome_automation` прив'язані до одного студента; auto-missed + повне списання через 18 годин (за відповідних умов). `20261004020100...`, `20261004091000...`: student reschedule та request workflow. | Груповий урок не можна завершувати/скасовувати legacy RPC або auto-missed. Окремий груповий результат, сповіщення; student request змінює лише участь, а не всю подію. |
| A06 / P0 | `20261002235900_lesson_edit_and_multicurrency_low_balance.sql`: `teacher_student_finance_health` використовує active individual rate і upcoming rows з lessons.student_id; `20261006201000...`: фінансовий поріг = поточний тариф × кількість уроків. `20261006093000...`: reconciliation після ledger insert. | Group-only студент без student_lesson_rate фактично не має коректного тарифного знаменника для coverage/blocking. Розширити read model та визначити reference tariff, що не є ціною групи. Не підміняти відсутні тарифи фіктивними індивідуальними. |
| A07 / P0 | `20261003150000...`, `20261003170000...`, `20261003212000...`: блоки, recurring reservations, горизонти, advisory locks, перевірки availability; materialize_recurring_lessons_internal вставляє один student_id, occurrence uniqueness. `20261005231500...`: актуальний schedule RPC/meeting_url. | Потрібна спільна teacher occupancy і взаємна перевірка група↔індивідуальний↔блок↔запити; projected series також резервують час за горизонтом. Не копіювати independent calendar engine. Допрацювати всі конкурентні write paths. |
| A08 / P0 | `20261008000600_central_learning_pause_policy.sql` та `20261008182600...`: pause/inactive учня скасовує його індивідуальні occurrences, зупиняє його series. | Пауза одного учасника не скасовує групу/серію. Окремі participant-стани, membership і future eligibility, без автоматичного списання за паузу. |
| A09 / P0 | `20261004183000_lesson_teacher_notes.sql`: teacher_note захищено column grants, доступ через RPC. Усі lesson API читають конкретні поля. | RLS тільки по рядках недостатній для приватних полів. Не давати учням прямого читання повного групового складу, фінансів/нотаток; окремий scoped read model. |
| A10 / P1 | `src/features/lessons/api/lessonsApi.js`, `recurringLessonsApi.js`, `students/api/studentDetailsApi.js`, pages TeacherSchedule, StudentSchedule, TeacherDashboard, StudentDashboard, TeacherStudentDetails; current selects/joins student_id, profiles:student_id. | Нормалізувати calendar event DTO, групові сторінки й форми, додати member-aware read API; legacy filters явні. |
| A11 / P1 | `20261010110000_materials_assignment_access_rules.sql`: create/update_assignment перевіряє lessons.student_id; `20261011190000...`: sync due date; `assignmentsApi.js` має lesson-level getter. | Не ослаблювати доступ. Індивідуальне завдання можна прив'язати до групового occurrence лише для підтвердженого учасника; read API фільтрує student_id. Bulk group assignment — окремий scope. |
| A12 / P1 | `scripts/backup-full-db.sh`, `verify-full-backup.sh` мають critical TABLE DATA inventory; `scripts/backup-metadata.sql` дозволяє точний allowlist cron commands. | Додати контрольні таблиці груп, settlement, reservation; нові cron commands потребують зміни whitelist та DR-репетиції. Бажано використовувати наявні job entrypoints з окремими гілками. |
| A13 / P1 | Компоненти TeacherSchedule 3297, StudentSchedule 1356, TeacherStudentDetails 2831, TeacherSettings 1979, TeacherFinance 1165, TeacherRequests 1074 рядків. | Точкова декомпозиція нової функціональності в feature-компоненти, не переписувати весь legacy UI. |
| A14 / P1 | Timezone discrepancy із попереднього аудиту: assignmentStatus.js та reminder SQL використовують Kyiv, lesson-linked due date — teacher schedule_timezone. | Для S0.7 business local date визначати єдиним teacher/series timezone contract; DST і межу дати перевірити; не розширювати загальний timezone-рефакторинг без потреби. |

P0 тут означає блокер безпечної реалізації групових уроків, а не наявну аварію або доведену критичну вразливість індивідуального функціоналу.

## 4. Архітектурне рішення (ADR, затверджене D01)

### 4.1. Порівняння альтернатив

| Варіант | Переваги | Недоліки | Рішення |
|---|---|---|---|
| Один lesson на кожного учасника | Простий зовнішній вигляд існуючого UI | Порушує teacher exclusion, дублює календар і статуси, руйнує recurrence та узгодженість ledger | Відхилити |
| Окрема `group_lessons` таблиця календаря | Мінімальні зміни індивідуальних lesson rows | Дві календарні системи; міжтабличні перетини потребують нового спільного booking core; дубльовані recurrence, notification, assignment references | Не рекомендується |
| Спільна `lessons` та `recurring_lessons` з типом, окремі групи й участь | Спільний teacher exclusion/таймлайн/meeting/occurrence IDs; менше дублювання | Потрібний контроль legacy RPC, групові ставки, student occupancy, безпечні проекції | **Рекомендується** |

Таблиця `lessons` — календарна подія, а не список учнів. Індивідуальний урок залишається тим самим записом зі student_id. Групове заняття має group_id, а не «головного учня»; усі учасники представлені окремими рядками participation.

```mermaid
erDiagram
    TEACHER_STUDENTS ||--o{ GROUP_MEMBERSHIPS : eligible
    LESSON_GROUPS ||--o{ GROUP_MEMBERSHIPS : includes
    LESSON_GROUPS ||--o{ GROUP_RATE_VERSIONS : has
    GROUP_RATE_VERSIONS ||--o{ GROUP_RATE_TIERS : configures
    LESSON_GROUPS ||--o{ RECURRING_LESSONS : schedules
    LESSON_GROUPS ||--o{ LESSONS : schedules
    RECURRING_LESSONS o|--o{ LESSONS : occurrence
    GROUP_RATE_VERSIONS ||--o{ LESSONS : snapshot_source
    LESSONS ||--o{ LESSON_PARTICIPANTS : records
    GROUP_MEMBERSHIPS ||--o{ LESSON_PARTICIPANTS : participates
    LESSONS ||--o{ GROUP_SETTLEMENT_REVISIONS : settles
    GROUP_SETTLEMENT_REVISIONS ||--o{ GROUP_SETTLEMENT_ITEMS : records
    LESSON_PARTICIPANTS ||--o{ GROUP_SETTLEMENT_ITEMS : priced
    GROUP_SETTLEMENT_ITEMS ||--o| STUDENT_FINANCE_TRANSACTIONS : charge_root
```

Фізичні назви наведено як проект контрактів, не як виконану міграцію. FK/типи/індекси остаточно уточнюються в Проході II в межах погодженої поведінки.

### 4.2. Сутності й інваріанти

| Сутність | Призначення / ключові поля (проект) |
|---|---|
| lesson_groups | id, teacher_id, name, status active/archived, optional description, created_at; owner-scoped; архівування не видаляє даних |
| group_memberships | id, group_id, teacher_id, student_id, effective_from, effective_to (exclusive), audit fields; non-overlapping time ranges для пари group/student; FK до teacher_students та group owner |
| group_rate_versions | id, group_id, teacher_id, effective_from/to, currency, standard_amount_per_person_minor, optional source_template_id, audit; non-overlapping ranges; відсутність тарифа блокує створення/settlement за правилами нижче |
| group_rate_tiers | rate_version_id, present_count >= 1, amount_per_person_minor; UNIQUE(version,count); відсутній tier → стандартна ставка, не інша група/individual tariff |
| optional teacher_group_rate_templates | шаблон конфігурації, який копіюється; подальше редагування шаблону незалежне. Не обов'язковий для першого релізу |
| lessons / recurring_lessons | `lesson_kind = individual/group`, group_id nullable, student_id nullable виключно для group. CHECK рівно один тип цілі; FK за teacher_id. Group occurrences посилаються на group series того ж owner/групи. Старі записи default individual; не чіпати існуючий price snapshot. Груповий price source — окремий group_rate_version_id + знімок конфігурації; legacy individual price поля залишаються NULL для group. |
| lesson_participants | id, lesson_id, teacher_id, group_id, student_id, membership_id, status, planned snapshot/eligibility, audit; UNIQUE(lesson_id,student_id); FK за teacher, group і membership; історичні записи не видаляються. Attendance не тотожна членству. |
| student_lesson_reservations | внутрішня проекція зайнятості individual + group participant, lesson_id, student_id, starts_at/ends_at, active; exclusion(student_id, tstzrange). Міграційний backfill лише активних нескасованих individual; автоматична синхронізація в тій самій транзакції з calendar writes. Учасник, що відмовився/на паузі, звільняє свою зайнятість, не час викладача. Рішення захищає від міжсерійних і concurrent конфліктів. |
| group_settlement_revisions | lesson_id, revision, request idempotency key, finalized_by/at, reason, present_count, applied version/tier/currency snapshot, previous_revision; immutable; unique(lesson_id,revision), unique scoped request key |
| group_settlement_items | revision_id, participant_id, charge_kind (tuition/absence_compensation/none), amount_minor >= 0, currency, reason; UNIQUE(revision_id,participant_id); FK до того ж lesson/owner; 0 означає відсутність ledger root |
| student_finance_transactions (extension) | nullable group_settlement_item_id (та/або participation reference), existing lesson_id kept for root. Legacy root uniqueness scoped to individual rows; group root unique per settlement item; DB constraints/guard забезпечують узгодженість lesson/student/teacher. Reversal посилається на root/head існуючим способом. |

Для reservation необхідно зберегти existing student exclusion on lessons як додаткову гарантію для legacy individual і не замінювати DB constraint лише перевіркою UI. Race tests — обов'язкові. Механізм збереження резервувань на recurring горизонтах має враховувати projected periods, навіть коли конкретне заняття ще не матеріалізовано; існуючі teacher pattern checks розширюються, student pattern checks використовують membership periods.

### 4.3. Життєвий цикл групи та складу (D02)

- Учитель може створювати, перейменовувати, архівувати/відновлювати свої групи. Рекомендується створення чернетки навіть без учнів, але планування вимагає активної групи, дозволеного складу й тарифу. Правило мінімуму при створенні групи — пропонуємо щонайменше два активні члени для першого планування (після виходу члена група може тимчасово містити одного; груповий тип не перетворюється на individual).
- Учень може одночасно бути учасником кількох груп того самого викладача та відвідувати індивідуальні уроки; календарні конфлікти заборонені. Членство не створює нового auth-акаунту, балансу чи teacher_student.
- Додавання/вихід мають локальну дату набрання чинності, не в минулому. Не видаляють попередні membership/attendance. Перегенерувати учасників лише майбутніх незавершених occurrences за погодженим effective date, не створюючи дублікати; підтверджені відмови не перезаписувати.
- Архівування: блокувати нові occurrences; завершити/зупинити серію й явно показати майбутні заняття, які скасовуються без списань. Не перезапускати серії мовчки після restore. Не архівувати з незакритим минулим settlement без попередження/окремого завершення.

### 4.4. Статуси заняття й учасника (D03)

| Рівень | Стани (бізнес-значення) |
|---|---|
| Lesson | scheduled (майбутній або очікує підсумку), completed (заняття відбулося), missed (не відбулося через відсутність усіх, підтверджено викладачем), cancelled (скасовано всю подію) |
| Participant | expected, present, absent, excused_early, excused_late, paused, withdrawn; окремий timestamp/reason; часткову присутність викладач відносить до present/absent вручну в першому релізі, без погодинного тарифу |
| Settlement | not_finalized, finalized; correction як нова ревізія з обов'язковою причиною. Не прирівнювати cancelled/excused до платежу. |

Після завершення часу викладач відмічає статус кожного очікуваного учасника, бачить серверно розраховані суми та підтверджує результат. Не дозволяти settlement із невідомою присутністю або до початку заняття; пропозиція — саме після ends_at, щоб нарахування врахувало фактичний склад. Якщо N=0, викладач фіксує missed (усі відсутні) або cancelled за відповідною причиною. При cancelled з ініціативи викладача — 0 усім. За неявку/пізню відмову компенсація тільки за явним рішенням, без автоматичного списання.

## 5. Тарифи та фінансовий контракт (D04–D06)

### 5.1. Тарифна функція (D04)

Зберігати канонічну стандартну суму **за одного присутнього** у minor units. UI може ввести загальну суму для певної кількості учнів і показати її розрахунок на одного, а також ввести опційні альтернативи за N. Для точної рівності: якщо вводиться сума за всю групу, вона має ділитися на N з точністю валюти; інакше запропонувати змінити суму/ввести ставку на одного, не розподіляти нерівні копійки приховано. Не вводити окремі договірні ставки конкретним членам групи.

Для N фактично присутніх:
- N=0 → нуль звичайної вартості, division-by-zero неможливе.
- Якщо налаштований tier саме для N, per-person = tier[N].
- Інакше per-person = standard_amount_per_person; відсутній tier не означає автоматичного перерозподілу вартості групи або переходу на індивідуальний тариф.
- Стандартна сума учня залежить виключно від його present status та однакового тарифного правила. Якщо склад групи змінюється, стандартна ставка не змінюється, доки не створено нову версію.
- Неявка/pізня відмова: за замовчуванням 0; optional ручна компенсація окремо, з причиною та сумою у валюті snapshot. Завчасна відмова, paused/withdrawn і teacher cancellation → 0, без компенсації.
- Будь-яке відхилення від однакового регулярного тарифу через специфічні компенсації — явна разова операція, а не пільговий тариф.
- Preview не є ledger. Перед підтвердженням сервер повторно розраховує ціни і перевіряє актуальність draft/revision, відхиляє застарілий preview, не довіряє сумам клієнта.

| ID | Конфігурація та присутність | Перший | Другий | Сума нарахувань |
|---|---|---:|---:|---:|
| GL-FIN-01 (погоджено) | 850 UAH/2; tier 1=550; 1 присутній, 1 неявка; компенсації немає | 550 | 0 | 550 UAH |
| GL-FIN-02 | Обидва присутні | 425 | 425 | 850 UAH |
| GL-FIN-03 | 1 присутній, optional manual compensation=300 за неявку | 550 | 300 | 850 UAH |
| GL-FIN-04 | 18 EUR/2; tier 1=12; обидва присутні | 9 | 9 | 18 EUR |
| GL-FIN-05 | 1 присутній, 1 неявка, без компенсації | 12 | 0 | 12 EUR |
| GL-FIN-06 | 1 присутній, manual compensation=6 | 12 | 6 | 18 EUR |
| GL-FIN-07 (пропозиція) | Без альтернативи: 18/2, один присутній | 9 | 0 | 9 EUR |
| GL-FIN-08 (пропозиція) | 1 присутній, 1 завчасно відмовився; tier 1=12 | 12 | 0 | 12 EUR |
| GL-FIN-09 (пропозиція) | Усі відсутні, без ручних компенсацій | 0 | 0 | 0 |
| GL-FIN-10 | Викладач скасував усе заняття | 0 | 0 | 0 |

Сума нарахувань НЕ дорівнює касовому доходу. Платіж, FX receipt, податкові snapshots формуються лише чинним платіжним процесом, не settlement.

### 5.2. Версії тарифів і часовий контракт (D05)

- Teacher local business date або timezone серії, зафіксований у occurrence. effective_from включно, effective_to виключно; не встановлювати нову ставку заднім числом.
- Новий тариф редагує лише future unstarted/unfinalized outcomes, eligible за pricing_date; snapshot конфігурації прив'язаний до заняття, а остаточний tier N визначається за фактом відвідування. Завершені/розпочаті записи і ledger immutable.
- Використовувати наявну політику викладача keep_original / target_date_tariff і для груп: у першому випадку зберігається original pricing_date, в другому — перерахунок за датою перенесення до початку заняття; окремий group tariff source, не student rate. При зміні серії нові occurrences мають свої дати; перенесений occurrence зберігає occurrence identity.
- Snapshot планового складу/refresh та тарифів під час materialization; при початку уроку заморозити склад та конфігурацію. Фінальна ревізія зберігає N, ідентифікатор rate/tier, валюту, суму на одного, індивідуальні суми, обґрунтування компенсацій. Не відновлювати історію з поточного membership або шаблону.
- Якщо тариф відсутній, повідомляти в UI і не матеріалізувати нове платне заняття без повноцінного tariff snapshot; horizon worker фіксує контрольовану причину пропуску/нагадування, не генерує частково створений урок.

### 5.3. Ledger і коригування (D06)

Єдина таблиця `student_finance_transactions` та чинні balances (SUM(amount_minor) за teacher, student, currency); рядки payment/payout/tax/FX не змінюються. Корені групових списань зберігають transaction_type lesson_charge та signed negative amount, lesson_id і settlement item reference; існуючі фінансові read models доповнити і перевірити, а не створювати окремі групові гаманці чи pseudo-payments. Компенсацію відсутнього позначати окремим charge_kind, щоб UI відрізняв її від tuition. Для нульового підсумку фінансовий рядок не створюється. Відсутність ledger row не означає відсутність історії участі.

Finalize RPC: auth teacher → ownership → lock group/lesson узгодженим порядком → перевірка expected revision та idempotency key → серверний розрахунок → immutable revision/items → ledger roots → оновлення outcome → цільові notifications → commit. Помилка будь-якого учасника відкочує всю операцію. Повтор submission повертає попередній результат; повтор key з іншим payload відхиляється; паралельні finalize не створюють дві ревізії.

Correction RPC: окрема учительська дія з причиною, отримує очікувану версію. Блокування заняття, append-only reversal актуальних змінених root chains, нова complete revision, нові root тільки для учасників зі зміненим підсумком, незмінені залишають свій активний root. Нові нульові items — без root. Один актуальний active charge state на учасника. Якщо змінено статус presence, N може змінити ціни інших учасників: розрахувати, показати preview і зафіксувати всі зміни атомарно. Перевірити repeated correction, 9→12→9, зміна present count, відкат до 0, негативні/нульові суми, double-submit. Історичний ledger не UPDATE/DELETE, не переписувати первинні transactions. Ревізія має явно посилатися на чинний root для незмінених учасників, щоб зафіксувати стан нового підсумку.

Параметри списання: business time = actual (rescheduled) lesson.starts_at; created_at = момент запису. Для group corrections пропонується однаковий lesson-business-time у фінансових деталях із явно видимим audit timestamp; legacy history semantics не змінюються. Teacher balances, receipt/tax/FX snapshots, correction/transfer payments — не перераховувати.

Чинний manual adjustment RPC існує (`20260928213000_finance_rpc.sql`), але не використовувати його як неструктурований спосіб групового нарахування: інакше відсутні FK до участі, attribution, idempotency і розрахунок N.

### 5.4. Баланс, low-balance та financial-access (D07)

Найважливіше окреме продуктове рішення. Нині `teacher_student_finance_health` має current_rate з individual rate, а policy thresholds = current_rate × N уроків. Лише підключення group ledger не дає правильного подальшого розрахунку для group-only.

Пропозиція:
1. Зберегти єдині валютні баланси учня та чинну FX/rounding модель.
2. Передбачувана вартість upcoming подій = individual snapshot або стандартна групова ставка (з уточненням «орієнтовно, залежить від присутності» за наявності tiers). Не показувати майбутню ціну як остаточну. Якщо членство/eligibility відсутнє, не враховувати в coverage.
3. Coverage розраховувати у хронологічному порядку всіх майбутніх відвідувань; обидва види уроків. Зберегти логіку missing FX, sorting, округлення. Для групових charges відокремити lesson tuition та absence compensation в UI; пропозиція: одна заборгованість за одним occurrence на студента, навіть якщо є reversal/replacement history, не рахувати два уроки.
4. Ввести **reference tariff** для діючих порогів (не тариф на сам урок): за наявності активного індивідуального тарифу залишити його як default, для group-only брати стандартну per-person ставку єдиної активної групи. Якщо кілька груп і немає individual rate, default не вгадувати: явний вибір викладачем групи-джерела, або підказка про необхідність вибору. Для mixed mode дозволити явний вибір джерела за потреби. Зберегти source type/id; не редагувати довільну суму учню в групі. Фінансовий доступ використовує reference тільки для порогів/рекомендованого платежу; майбутнє покриття використовує фактичні прогнозні вартості.
5. Якщо reference відсутній/невалідний/архівована група, UI показує «не налаштовано» та всі реальні валютні баланси, не приховує борг, не створює штучний zero-rate і не знімає existing блок автоматично через відсутність тарифу. Перехід/вибір reference має прогноз порогів та контрольований reconciliation. Політика для group-only/mixed, у кого reference змінюється, затверджена D07; фактичні threshold/reconciliation сценарії підлягають прийманню.
6. Financial block не видаляє membership, не скасовує групу і не змінює тариф інших. Поведінку UI обмежень для заблокованого учня зберегти аналогічною поточній; груповий student RPC не може обійти guard. Якщо історична присутність уже відбулася, фінансовий outcome не залежить від поточного access flag. Учитель бачить стан і керує участю явно.

## 6. Календар, recurrence, паузи, сповіщення (D03, D05, D08)

- Єдина подія calendar DTO: lessonId, kind, start/end, status, recurrence, meeting_url, title; teacher видить назву групи й roster/кількість; student — тільки свою membership/attendance/price. Не дублювати подію за кількістю членів.
- Підтримати одноразове та регулярне заняття, ті самі duration/workday/interval/valid until/timezone/horizon policies. Для серії — occurrence date immutable; move single occurrence або edit/cancel future series; historic sessions незмінні. При materialization розклад, учасники і tariff snapshot створюються атомарно. У teacher projection групи присутні також за межами матеріалізації; availability група, індивідуальні, schedule blocks, extra lesson requests — усі взаємно враховуються.
- Існуючий teacher GiST exclusion не знімати; student occupancy projection + lock protocol обов'язкові для фактичної конкуренції. Синхронізувати create/update/cancel/reopen/materialize/attendance release/learning pause, застосувати один порядок блокування (teacher → group/series/lesson → sorted students) без deadlocks між існуючими worker paths; уточнити при реалізації. Тест з двох одночасних транзакцій: дві події/блок не можуть успішно накластися, незалежно від типу. Конфлікти майбутньої серії за горизонтом виявляти, не лише після генерації.
- Групове перенесення виконує викладач і повідомляє всіх запланованих учасників; учень не переносить усю групу. Запит учня на відмову стосується власної участі; early/late window teacher settings і snapshot розрахунку, early автоматично без списання; late статус фіксується, компенсація лише вручну (D03, D08).
- Пауза: тільки участь конкретного учня у датах pause_from..pause_until виключно з нарахувань; не зупиняти групову recurring series. Запланована майбутня пауза не заважає заняттю поза її межами. Дострокове resume може відновити тільки майбутню участь за наявності membership/вільного часу, явне повідомлення та перевірка; не відновлювати автоматично раніше скасовану цілу подію. Inactive учня: майбутня участь припиняється, не весь урок/група; при restore — явне повторне включення за аналогією існуючої політики. Якщо після змін очікуваних немає, викладачу повідомлення; не створювати нові без складу; існуючий майбутній слот потребує рішення викладача, не автоматично стягується оплата.
- Worker outcome: для груп окреме нагадування викладачу про незавершений attendance; **не auto-missed/auto-charge через 18 годин**. Індивідуальні cron повністю зберігають поведінку. Краще dispatch у існуючих cron entrypoints (не змінювати розклад/allowlist без необхідності).
- Notifications: один teacher reminder на occurrence, per-member notifications щодо своєї участі/сум, membership, tariff effective date, cancellation/move. Dedup by event+recipient+revision/occurrence, replay не дублює. Не повідомляти фінансові дані іншого учня або причини його неявки.

## 7. RLS та API-контракти

1. Нові таблиці — RLS enabled, deny anon, read only необхідні колонки/рядки, записи тільки RPC; private settlement/locking helpers service/internal only; SECURITY DEFINER з `search_path = ''`, auth.uid/role/ownership/active checks і явні гранти.
2. Складені FK/unique забезпечують teacher↔group↔member↔lesson↔settlement, реєстрація користувача чи group ID не надає прав самі по собі. Студентський профіль не читає чужий профіль, roster, note, balance, adjustment reason. У student read model повертати лише назву групи, дозволений розклад/meeting link, власну участь, власну орієнтовну/фінальну суму. Meeting link для колишнього учасника після effective_to не доступний для майбутніх подій. Збереження власної історії та ledger підпорядковується чинним relationship/RLS semantics.
3. Не розширювати legacy student RLS `lessons` до цілих group rows; group_id nullable студент не стає власником події. Спеціальні scoped student DTO/RPC, захищені в БД навіть при прямому PostgREST invocation; teacher_note лише існуючим або новим teacher-only RPC. Для finance views, що залежать від group lesson rows, використовувати відповідний scoped projection, щоб security_invoker не губив групових учнів.
4. Перевірити кожен legacy RPC, навіть той, який в UI прихований: set_lesson_outcome, cancel_lesson, complete_lesson, update_lesson_schedule, request/resolve cancellation, reschedule/approve, create/generate/edit/cancel recurring, refresh prices, meeting update, notes, assignments. Операції, які містять single-student assumptions, повинні відхиляти group lessons (або звертатися до explicit group branch), а не падати через NULL і не стирати групу. Проаналізувати grants, trigger paths, cron і service_role без browser secrets.
5. Пропоновані RPC сімейства: create/update/archive group, set membership effective, set group rate version, list groups/member schedule/own participation, create/move/cancel group lesson/series, opt-out own attendance, preview/finalize/correct group settlement. Точні імена/підписи встановлюються в реалізації Проходу II згідно із затвердженим контрактом.

## 8. Frontend і межі продукту (D09)

Рекомендований UX:
- Teacher sidebar «Групи» (під керуванням учнями або самостійний розділ); список активних/архівних груп, картка з вкладками Учасники, Тарифи, Розклад, Історія занять.
- Teacher calendar: при створенні choose Individual / Group, одна подія зі зрозумілою назвою групи, груповий recurring editor, attendance/settlement dialog з таблицею учнів та preview суми.
- Teacher student card: групи, власний індивідуальний тариф не замінюється груповим, next lesson/recurrence включає обидва види; фінансова історія розділяє tuition і compensation; єдиний баланс.
- Student dashboard/schedule: групові заняття серед індивідуальних, власний тариф/статус, власний opt-out, meeting_url за правом доступу, без roster або контактів інших учнів.
- Teacher finance & student balance: існуючі загальні ledger/history/FX/tax read models, прогноз group fee з позначкою; коригування через груповий lesson detail. UI locale UA/EN/RU, shared Button/dialog/toast/pagination/unsaved changes, доступність і mobile view.
- Новий feature `src/features/groups/{api,lib,components,hooks}`; existing schedule/lessons/finance features інтегрують DTO та серверні API; UI без direct Supabase import. Не збільшувати монолітні route pages бізнес-логікою.
- Teacher templates у Settings Finance: **можливість**, не обов'язкова частина першої версії. Рекомендується відкласти UI шаблонів, якщо він не потрібний для створення груп; core group rates must have no dependency. У першому релізі UI шаблонів відкладено за D09; майбутній механізм copy-on-create/edit, зміни не поширюються на групи.
- Матеріали/завдання: мінімальна сумісність у Gate (призначити конкретному учаснику з прив'язкою до групового заняття та перевіркою membership/attendance, без витоку завдань інших); bulk assignment, group resource sharing, груповий чат, мінішколи, multi-teacher, різні ціни учням однієї групи, recurring payments, online acquiring, нові tax rules і white-label — поза scope. Чинні індивідуальні матеріали/завдання не ламаються.

## 9. План реалізації (погоджені великі проходи)

### I. Domain Design & Architecture Audit
Цей документ, погодження D01–D09, acceptance matrix. Завершено 27.12.2026. Міграції спочатку готуються та перевіряються ізольовано.

### II. Backend
Одна feature branch (рекомендація `feature/group-lessons` від 8bfe6ce). Підготовка additive migrations без редагування попередніх 75: schema constraints/RLS, membership/tariff, typed lessons/recurring, reservations, availability, participant lifecycle, settlement revisions, ledger extension, policy/read models, cron routing, backup validation. У межах одного великого backend проходу кілька логічних migration files/комітів допустимі для контрольованого застосування, але не вимагати від власника десятків мікрокроків. Нові pgTAP тести та статичні JS contract checks, isolated fresh + upgrade DB.

### III. Frontend
Group feature/data API, teacher group management, rates, calendar/recurrence/attendance, student read models/opt-out, finance/ledger/notifications, individual assignments compatibility, локалізації. Нові unit/component/regression tests. Зберегти legacy user flows.

### IV. Комплексне acceptance
Fresh DB + upgrade 75→N із synthetic existing rows, existing 523 pgTAP assertions + нові, 170 існуючих JS + нові, lint/build/hygiene. Concurrent multi-session SQL tests, browser smoke і негативні tenant tests, фінансові screenshots/snapshots. Не запускати fixture/pgTAP на робочій Cloud DB.

### V. Production readiness, deployment, приймання
Read-only preflight, verify target, last baseline Backup V2 та DR plan, перевірити Preview/dev target і ізоляцію. Безпечний expand migration, legacy client compatibility до ввімкнення групової функції (або контрольоване вікно за погодженням — старий frontend не повинен мати активного group data). Merge після CI. Контрольні hashes до/після upgrade, browser smoke teacher/student, новий verified Backup V2; оновити acceptance та DR checklist. Production тільки після явного дозволу. Не плутати Vercel rollback зі schema rollback; при проблемі forward fix або погоджений restore.

## 10. Acceptance matrix

| ID | Must-pass сценарій | Результат, який потрібно довести |
|---|---|---|
| GL-BASE-01 | Fresh migration + upgrade 75→N із legacy уроками/ledger | Старі UUID, student_id, timestamps, ціни, статуси, баланс і payments/FX/tax незмінні; default individual; 0 нових незапланованих ledger rows |
| GL-SEC-01 | Teacher A/B, чужий UUID групи/уроку/учня | read/write RPC та PostgREST відхилено або без рядків; чужа участь не створюється |
| GL-SEC-02 | Student A / Student B однієї групи | Тільки власні attendance, сума й дозволений calendar; не читає чужі профілі/баланси/нотатки/tasks/requests; не finalize і не move group |
| GL-SEC-03 | Anon, inactive, expired membership, cross-tenant FK | deny; майбутній meeting link недоступний; legacy приватні поля не витікають |
| GL-SEC-04 | Виклики старих RPC з group lesson id | Небезпечні legacy paths відхилено; no partial state/ledger writes |
| GL-GRP-01 | Створення/перейменування/архів/restore групи, членство | Дозволені лише власні активні учні; історія складу; без дубліката або overlapping membership |
| GL-GRP-02 | Додавання/вихід за effective date | Майбутній roster оновлено атомарно, минулі attendance і тарифи незмінні; немає дубльованих participants |
| GL-GRP-03 | Учень у двох групах і на individual | Сумісність календаря, єдиний balance; заборона конфлікту |
| GL-CAL-01 | Одноразове заняття з N учасниками | 1 teacher calendar row; по 1 own participation row у кожного учня; shared meeting_url |
| GL-CAL-02 | Group/individual/block/request конфлікти в обидва боки | Reject overlap; normalize adjacent non-overlap; недоступний слот не пропонується |
| GL-CAL-03 | Дві конкурентні транзакції, same teacher/student | Лише допустима операція commit; немає double booking навіть поза RPC UI |
| GL-CAL-04 | Recurring rule weekly/interval, finite/open horizon | Унікальний occurrence, projection, повторний worker ідемпотентний; cross pattern conflict за горизонтом |
| GL-CAL-05 | Перенесення 1 occurrence; edit/cancel future series | occurrence identity, правильний local date, збереження history; notification per participant, не дублюється |
| GL-CAL-06 | DST, teacher timezone different from student | Той самий instant і коректний business date, duration; tariff boundaries |
| GL-ATT-01 | 2 присутні, 1 присутній, жодного | Розділені statuses lesson/member; full attendance required for settlement; no division-by-zero |
| GL-ATT-02 | Early/late opt-out одним учнем | Подія для решти залишається; early=0, late optional manual compensation |
| GL-ATT-03 | Pause/resume/inactive одного учня | Група/серія не скасована; no charge for paused; future roster sync/reservations; historical unchanged |
| GL-ATT-04 | Teacher cancel group | No automatic charges; all participants notified; teacher/student reservations released |
| GL-AUTO-01 | 18h worker / repeat run | Individual auto-missed як раніше; group reminder only, без auto-missed/auto-charge, dedup |
| GL-RATE-01 | Дві групи з різними конфігами/валютами, templates | Незалежність; однакові ставки в групі; templates copy; overlaps invalid |
| GL-RATE-02 | Base+alternative N; missing tier; zero/negative/invalid N | Валідність даних, fallback тільки base; відсутність тарифу блокує відповідну операцію |
| GL-RATE-03 | Scheduled тариф version change; completed + started | Future eligible snapshots updated; завершене/розпочате не repriced; effective boundary |
| GL-RATE-04 | keep_original vs target_date_tariff move | Вірний group version/pricing_date, business timestamps; не змішувати з individual rate |
| GL-FIN-01–10 | Тарифні приклади розділу 5.1 | Очікувані точні minor units для кожного учня, відсутній zero ledger row |
| GL-FIN-11 | Duplicate finalize, same key / different payload / concurrent requests | Рівно одна settlement revision, один активний root на participant; різний payload reject |
| GL-FIN-12 | Помилка одного учасника при груповому списанні | Повний rollback, не часткове списання або partially finalized lesson |
| GL-FIN-13 | Correction presence 2→1 або 1→2, 9→12→9; revert to zero | Atomic recalculation, reversals + new roots, immutable original rows, історичні причини та accurate balance |
| GL-FIN-14 | Compensation add/remove/adjust | Лише explicit manual amount, reason, linked revision, невідповідний teacher/early/paused reject |
| GL-FIN-15 | Rescheduled charge history | effective_at=actual lesson.starts_at, created_at=event recording; currency/sign правильні; sorting stable |
| GL-FIN-16 | Actual payment/correction/transfer для group participant | Поточні payment accounts, FX, tax snapshots і receipts працюють без змін; settlement не створює payment |
| GL-POL-01 | group-only no individual rate | Баланс, coverage, low-balance, thresholds коректні через погоджений reference, missing FX handled |
| GL-POL-02 | mixed + multi-group / change reference / archive source | Детерміновані пороги, відсутність reference явно позначена; no silent unblocking, учасники інших груп незмінні |
| GL-POL-03 | Заблокований студент / override / actual attended | Немає bypass доступу; група не зупиняється; actual settlement не втрачається |
| GL-NOT-01 | Move, opt-out, finalize, tariff change, correction, duplicate worker | Правильні recipients, locale keys, відсутність чужих персональних даних, dedup |
| GL-MAT-01 | Індивідуальне завдання, прив'язане до group occurrence | Тільки own task; assignment due date sync; чужий participant access deny; legacy assignment unaffected |
| GL-UI-01 | Teacher Groups/Calendar/Finance, Student schedule/balance, mobile, UA/RU/EN | Усі інтегровані сценарії, без raw translation keys, form validation і unsaved changes |
| GL-DR-01 | Backup+verify нового schema baseline / recovery rehearsal | Нові critical tables/infrastructure, 13 файлів/checksum policy або погоджений новий контракт; restore із контрольними груповими учнями й балансами; cron не активувати без дозволу |
| GL-REG-01 | Увесь existing JS / pgTAP / lint/build / CI suite | Усі проходять без видалення/ослаблення чинних assertions; browser individual regression і hashes |
| GL-REL-01 | Schema+frontend compatibility, preview isolated, production pre/post | Немає небезпечного old-client group flow; preflight, backup, smoke/pass, release evidence |

Формальні сценарії — критерії приймання, затверджені разом із D01–D09. Результати залишаються неперевіреними до фактичного виконання. Обсяг нових SQL/JS тестів визначається реальною реалізацією; не підміняти інтеграційні тести source-regex перевірками.

## 11. Затверджені рішення D01–D09

| ID | Питання | Затверджене рішення |
|---|---|---|
| D01 | Архітектура | Єдині lessons/recurring_lessons з типом individual/group, окремі groups/membership/attendance/settlements, teacher overlap зберігаємо, student reservations |
| D02 | Склад/архів/мінімум учасників | Датоване membership; кілька груп + individual; чернетка без складу, для першого планування 2, при скороченні до одного не перетворювати на individual; archive без видалення |
| D03 | Attendance / відмови / усі відсутні | Present/absent визначає викладач; partial attendance ручна категоризація; early=0, late/missed optional manual compensation, teacher cancel=0; group не auto-missed, вручну закрити після кінця |
| D04 | Тариф | Standard per person + optional exact N tiers; no tier → base; загальна сума тільки якщо ділиться точно; 0 присутніх → 0 tuition |
| D05 | Versions / reschedule | Effective-dated group tariff, future refresh, frozen after start; keep_original/target_date_tariff з чинних settings; history immutable |
| D06 | Ledger/correction | Один ledger учня, per-participant settlement revision; no tax/payment side effects, append-only reversal+new root, повторні дії ідемпотентні. Manual compensation у валюті snapshot, reason required |
| D07 | Financial policy | Coverage за прогнозом обох типів уроку; reference tariff для block/recovery: individual default, group-only єдина група або явне джерело; missing reference не приховує debt й не знімає block |
| D08 | Recurrence/lifecycle/cron | Group recurring у спільному календарі; pause/inactive only own participation; group no auto charge; reminders and explicit attendance; відповідні notifications |
| D09 | Межі релізу / UI | Teacher Groups, teacher/student schedule, finance, membership-linked assignment; templates рекомендовано відкласти, bulk group materials/assignments, чат і школи — пізніше |

**Рішення власника (27.12.2026):** «Погоджую рішення D01–D09. Зафіксуй остаточну редакцію специфікації та переходимо до Проходу II — реалізації серверної частини групових уроків». Усі D01–D09 затверджено без змін; приклади GL-FIN-01 та 18/12 EUR з §2 збережено. За D09 UI шаблонів відкладено; мінімальна сумісність індивідуальних завдань із груповими occurrences входить у scope. Зміна бізнес-правил після цього потребує окремого погодження.

**Кінцевий висновок:** Прохід I закрито 27.12.2026. Затверджено additive, backward-compatible extension спільного календарного ядра та append-only ledger. Прохід II дозволено розпочати від baseline 8bfe6ce. Не ставити PASS для нових SQL/RLS/Production сценаріїв до їх фактичного виконання. Дозвіл на реалізацію не є дозволом на db push, застосування міграцій на Cloud, merge або Production deployment.
