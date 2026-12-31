# Gate S0.7 — Прохід III-A: Groups management foundation

Дата: 28.12.2026. Baseline archive commit: `710b8bcd3c53f027c19cce6fc9f9dc273f497fe9`.
Гілка власника: `feature/group-lessons-s07`.

Статус: **кандидат до локального приймання**, не Production release.

## Реалізація

- Lazy teacher-only route `/teacher-dashboard/groups`, посилання у teacher sidebar.
- Feature API для RLS-scoped читання груп, membership та rate history; записи тільки через чинні RPC. Жодних нових міграцій.
- Створення/редагування групи; активні/архівні; явне підтвердження archive/restore (archive зупиняє future series та скасовує future lessons; restore не запускає їх автоматично).
- Датоване членство учня; завершення членства з exclusive end date; історичні записи не видаляються. Вибір з чинного `listActiveStudents`.
- Версії тарифу незалежно по групах; валюта явно обирається для першого тарифу; current version може бути попередньо заповненою основою нового. Standard та optional exact-count tiers — сума **за одного учасника**, не загальна ціна. Фінальні розрахунки та snapshot updates тільки в SQL.
- Повторно використовуються Button, ConfirmDialog, UnsavedChangesDialog, useUnsavedChangesGuard, toast, PaginationControls, scheduleUtils, finance formatting, profile/settings APIs, CSS theme. Для нового списку використовується звичайна пагінація по 20 записів; окрема глобальна page preference не додана.
- Спільна утиліта `features/finance/lib/moneyInput.js`: дослівно перенесено функції парсингу та форматування вводу з TeacherStudentDetails, без зміни payment semantics. Групові ліміти перевіряються окремо в groupForms.
- UA/EN/RU: групові форми, помилки, всі дев'ять backend group notification keys, форматування group standard/settlement amounts у наявному Notifications.
- Read workspace/detail hooks розділені від компонентів, race guard при зміні group id/refresh, помилки завантаження/повтор, blocking duplicate submit, unsaved navigation.

## Межі

III-A не додає групові календарні події, recurrence, attendance/settlement, student-facing group schedule, фінансову інтеграцію або assignment picker. Вони — наступні інтеграційні блоки Проходу III. **Не створювати реальних групових даних/занять на Cloud або Production, не merge в main, не deploy цей кандидат окремо.** Діючий старий frontend ще не сумісний з активними group lessons. Групові management RPC можуть генерувати сповіщення, тому browser acceptance тільки на локальній ізольованій БД з синтетичними учнями.

## Перевірено в середовищі підготовки

- `node scripts/check-architecture.mjs`: PASS.
- `node --test tests/*.test.js scripts/tests/*.test.mjs`: PASS 192/192 (180 existing, 12 new).
- Нові тести: decimal parsing + legacy payment compatibility, amount limits, tiers, dates/ranges, error mapping, SQL RPC signature/static API checks, teacher-only routing, shared components/locale parity. Source checks не замінюють browser або integration testing.
- `git diff --check`: PASS.
- Повний dependency install offline неможливий (npm ENOTCACHED). ESLint, Vite build, UI/browser та реальна DB integration не запускались у середовищі підготовки; це обов'язкове локальне приймання власником.

## Локальний контрольний прохід

1. Перевірити, що HEAD = `710b8bc`, branch = `feature/group-lessons-s07`, clean tree. Розпакувати ZIP у корінь repo. Не застосовувати поверх іншого HEAD.
2. Виконати `git diff --check`, `npm run check:architecture`, `node --test tests/*.test.js scripts/tests/*.test.mjs`, `npm run lint`, `npm run build`. Очікування: усі існуючі й нові 192 JS tests (якщо немає інших внесених тестів).
3. Перед запуском dev впевнитися у **локальному** Supabase target і 80 міграціях; не відкривати Production для тестових мутацій. Не reset локальні дані без окремої згоди, якщо вони потрібні.
4. Browser smoke: teacher sidebar → Groups. Створити тестову групу (порожній склад), перейменувати, додати двох синтетичних активних учнів, перевірити дату/історію, завершити одного з майбутньої дати. Перевірити duplicate membership, invalid inputs, відхід із незбереженої форми.
5. Тариф EUR 9 per person + exact count 1 = EUR 12, майбутня нова версія; повторна кількість присутніх у формі відхиляється. Переконатися, що попередні записи збережені. Перевірити independent group rate, UA/EN/RU, mobile та responsive.
6. Archive/restore порожньої тестової групи: підтвердження, фільтри, історія. Не створювати групових уроків у цьому блоці. Student route /teacher-dashboard/groups не допускається. Notifications не показують raw translation keys.
7. Регресія: картка індивідуального учня, введення дробової суми платежу (UI валідація, лише синтетичні записи), наявні календар, баланс, історія. Після PASS — окремий коміт у чинній feature branch, push/CI.
