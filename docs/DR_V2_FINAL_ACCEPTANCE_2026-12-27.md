# English Classes CRM — Disaster Recovery V2
## Final Acceptance Protocol & Runbook Appendix

**Дата:** 27.12.2026  
**Результат:** PASS — контрольоване DR-відновлення і фінальне очищення  
**DR project:** english-classes-dr-v2  
**DR reference:** pawsembxxywhczfyylvb  
**Recovery code baseline:** 440246aee03fb0cc900729ac0013badd66c54dd5  
**Migration fingerprint:** 3ea519b5ab01c33db8d51c9cbf2d1236

## 1. Предмет і межі протоколу

Протокол фіксує результати виконаних користувачем перевірок, наданих SQL/HTTP/CLI-звітів та спостережень у браузері. Він не є повторним запуском цих перевірок або незалежним аудитом Production. Точний час створення резервної копії та виміряні RTO/RPO цим протоколом не встановлюються. Висновок стосується відновлення зазначеного baseline у DR, а не наступних змін у гілці feature/payment-accounts-management.

## 2. Результати приймання

| Компонент | Доказ | Результат |
|---|---|---|
| База даних | Початкове приймання 22/22, 74 міграції, 57 public policies, контрольні кількості записів | PASS |
| Secrets | APP_URL відновлено; фінальний інвентар із 8 імен | PASS |
| Edge Functions | invite-student, refresh-finance-fx-rates, resolve-payment-tax: ACTIVE, verify_jwt=true | PASS |
| HTTP gateway | Запити без авторизації та з недійсним JWT: 6/6 відмов | PASS |
| Анонімний REST | 11/11 перевірок, включно з приватними схемами | PASS |
| Auth та RLS | Реальні HTTP-входи, контрольні ролі, власні дані, ізоляція чужих даних | PASS |
| Налаштування викладача | Legacy/v2 RPC, два різні графіки, взаємна ізоляція | PASS |
| Зв’язки викладач–учень | Дві контрольні пари, ідемпотентність, cross-tenant denial, server-only RPC denial | PASS |
| Email invitation | Реальний лист, правильний DR redirect, створення пароля, повторний вхід, logout; базове SQL-приймання 23/23 | PASS |
| Password recovery | Реальний лист, новий пароль працює, старий відхилений, logout; SQL 17/17 | PASS |
| Google OAuth | Реальний допуск, прийняття запрошення 24/24, повторний вхід 24/24, logout | PASS |
| Google negative admission | Реальний незапрошений Google-користувач відхилений hook з 403; акаунт не створено; signup повторно вимкнено | PASS |
| Google invitation security | Hook 7/7; RPC privileges 7/7; HTTP denials 10/10; admission rehearsal 7/7; acceptance rehearsal 11/11; HTTP 20/20; реальна Google session 7/7 | PASS |
| Business functionality | 7 SQL-груп, реальні HTTP-входи 4 ролей/акаунтів, rollback, контроль незмінності даних | PASS |
| Final cleanup | 55 таблиць, rollback, COMMIT, незалежний READ ONLY snapshot, 9/9 safety guards | PASS |

Серверні бізнес-групи: календар і ledger; повторювані уроки, тарифи та паузи; платежі, податкові та FX snapshots; фінансовий доступ; матеріали, завдання і сповіщення; платіжні інструкції; час нагадувань. Тестування бізнес-змін виконувалося в SQL із rollback, а не через реальні браузерні/HTTP мутації.

Проміжні FAIL у перевірках session_cleanup були пов’язані з активною браузерною сесією. Після фактичного logout повторні перевірки отримали PASS. Негативний Google preflight із некоректним форматом адреси після введення належної адреси також отримав PASS.

## 3. Фінальне очищення — 89.E.7.1

Скрипт: DR_Final_Cleanup_440246a.py. Результат: acceptance PASS; commit VERIFIED. Перевірено 55 таблиць у визначеному скриптом обсязі. Використано SHA-256 детерміновано впорядкованого JSON-представлення рядків; порівнювалися також очікувані залишки змінених таблиць. Спочатку виконано rollback-репетицію, потім підтверджений COMMIT та незалежне читання.

| Таблиця | До | Після | Видалено |
|---|---:|---:|---:|
| auth.identities | 15 | 10 | 5 |
| auth.users | 13 | 8 | 5 |
| crm_private.email_invitation_admissions | 6 | 5 | 1 |
| crm_private.pending_google_invitations | 2 | 1 | 1 |
| public.profiles | 13 | 8 | 5 |
| public.student_financial_access_state | 7 | 6 | 1 |
| public.teacher_settings | 4 | 2 | 2 |
| public.teacher_students | 9 | 6 | 3 |
| public.teacher_working_hours | 28 | 14 | 14 |
| **Разом** | | | **37** |

Видалено 5 контрольних акаунтів і лише визначені тестові пов’язані записи. 46 інших таблиць не змінилися; залишки змінених таблиць відповідають очікуваному стану. Видалено також спожитий тестовий Email admission та прийняте тестове Google-запрошення. Історію справжніх записів збережено в межах перевіреного inventory. Google-акаунти поза DR базою не видалялися.

## 4. Фінальний inventory

| Таблиця | Кількість |
|---|---:|
| auth.users | 8 |
| auth.identities | 10 |
| auth.sessions | 0 |
| auth.refresh_tokens | 0 |
| public.profiles | 8 |
| public.teacher_students | 6 |
| public.teacher_settings | 2 |
| public.teacher_working_hours | 14 |
| public.lessons | 184 |
| public.payments | 37 |
| public.student_finance_transactions | 122 |
| public.notifications | 78 |
| public.assignments | 5 |
| public.material_access_events | 0 |
| public.student_financial_access_state | 6 |
| crm_private.email_invitation_admissions | 5 |
| crm_private.pending_google_invitations | 1 |
| supabase_migrations.schema_migrations | 74 |
| cron.job | 5 |
| cron.job_run_details | 0 |

Усі 8 історичних Auth-користувачів заблоковані; хеші їхніх паролів відсутні. Немає відкритих Email admissions та pending Google invitations. Усі 5 cron jobs неактивні. Це навмисний захисний стан тестового відновлення, а не готовий стан для обслуговування реальних користувачів.

## 5. Конфігурація DR

- APP_URL: http://127.0.0.1:5174; локальний Vite на відокремленому Git worktree (detached HEAD).
- Google Cloud DR: окремий проект english-classes-dr-v2, OAuth External / Testing, контрольовані test users.
- SMTP: стандартний Supabase SMTP, фактичне приймання листів на контрольовану дозволену адресу; масова доставність та production SMTP не перевірені.
- Auth: public signup вимкнено; Email та Google увімкнено; Phone та anonymous disabled; підтвердження Email увімкнено. Before User Created Hook перевірено.
- Data API відновлено; перевірено анонімне обмеження даних та приватних схем.
- Для psql використано DR Session pooler aws-1-eu-west-2.pooler.supabase.com, порт 5432, postgres.<DR_REF>, TLS verify-full та завантажений сертифікат CA. Паролі, ключі та токени не зберігаються в цьому протоколі.
- Фінальні скрипти підтвердили незмінність локального Git і Production CLI link; не виконували relink чи production deploy. Це не є окремою перевіркою вмісту хмарної Production.

## 6. Явно неперевірені сценарії

Звітом Business Acceptance не виконано:
1. Browser business CRUD.
2. HTTP business mutations.
3. Global cron dispatch.
4. External FX/tax provider calls.
5. Exhaustive local pgTAP suite.

Існування та gateway-захист Edge Functions не тотожні повному прийманню їхніх зовнішніх FX/tax інтеграцій. Контрольовані SQL бізнес-тести не є повним E2E браузерним тестуванням. RTO/RPO не вимірювалися в рамках цього звіту. Production cutover не виконувався.

## 7. Доповнення до DR Runbook

Нижче рекомендований порядок наступної репетиції, а не нові обов’язкові тести поточної репетиції.

1. Незалежно перевірити резервну копію та її контрольні суми, встановити відповідність backup metadata і Git baseline.
2. Створити окремий DR проект, встановити явний allowlist DR reference. Заборонити операції щодо Production. Для підключення до БД використовувати перевірене TLS-з’єднання і параметри саме DR.
3. Відновити структуру, дані, приватні схеми, міграції, права і необхідні розширення згідно з документацією Backup V2. Відновити Auth у контрольованому стані: історичні користувачі заблоковані; неактивні сесії, відсутні старі refresh tokens та хеші паролів. Не запускати відновлені cron jobs.
4. Відновити DR Auth configuration, secrets, Edge Functions за інвентарем і перевірити їхні версії та доступи. Не переносити Production ключі в DR.
5. Перевірити реальні Email та Google сценарії лише на контрольованих акаунтах. Якщо для Google admission тимчасово дозволяється signup, спочатку перевірити активний admission hook, потім повернути signup у disabled; незалежно перевірити остаточну конфігурацію.
6. Виконати DR_Business_Acceptance_440246a.py або його версію, адаптовану до актуального baseline. SQL rollback, HTTP із контрольними акаунтами, logout, незалежна перевірка даних і безпеки.
7. Виконати контрольоване фінальне очищення: preflight, inventory snapshot, rollback, перевірка відсутності сторонніх змін, явна авторизація COMMIT тільки для точних тестових рядків, незалежна post-commit перевірка. DR_Final_Cleanup_440246a.py прив’язаний до конкретної репетиції, UUID та контрольних кількостей; не запускати повторно на очищеній базі або іншому backup без адаптації.
8. У разі FAIL зупинитися, визначити причину, перевірити фактичний стан транзакції та ціль, не повторювати destructive операції при невідомому результаті COMMIT. Не relink до Production.
9. Зберегти звіти та протокол із датою, Git baseline, backup metadata і заявленими межами тестування. Не включати ключі, токени, паролі чи реальні Email.

## 8. Умови реального аварійного переключення

Окреме рішення власника і окремий cutover runbook. Перед переключенням потрібно перевірити актуальність backup та допустиму втрату даних, процедуру повторного допуску історичних користувачів (і відновлення паролів/Google за потреби), production SMTP, Google audience/redirects для фактичного домену, APP_URL, project-specific keys, доступи API/RLS, зовнішні інтеграції, контрольоване відновлення cron, DNS/frontend deployment та rollback-план. Не розблоковувати історичних користувачів і не активувати cron в тестовому DR за цим протоколом.

## 9. Підсумок

- 89.E.6.D.6 — Business Functionality Recovery: PASS у заявленому обсязі.
- 89.E.7.1 — Final Cleanup Acceptance: PASS, COMMIT VERIFIED.
- Практична DR V2 rehearsal: PASS.
- Live Production Cutover: NOT EXECUTED (поза обсягом репетиції).

Цей файл — самостійний додаток до документації Backup V2 / DR Runbook. Існуючі файли репозиторію ним автоматично не змінювалися. Протокол може бути доданий до docs після перевірки власником.
