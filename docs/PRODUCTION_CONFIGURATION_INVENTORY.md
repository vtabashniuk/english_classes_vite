# Production Configuration Inventory — English Classes CRM

Gate S0 / 86.5.A–B. Captured 2026-12-07 from Dashboard screenshots, supplied Vercel build log and local Git output. No Production changes. Values of secrets deliberately omitted. This is a point-in-time inventory, not proof of recovery.

## Vercel

| Setting | Observed value |
|---|---|
| Project | english-classes |
| Project ID | prj_EP2xQmdzjNpugfZpHhpzKBazph8G |
| Workspace URL slug | vtabashniuk-9271s-projects |
| Plan | Hobby |
| Domain | https://english-classes-sigma.vercel.app |
| Git | vtabashniuk/english_classes_vite |
| Production branch | main |
| Production commit | 440246aee03fb0cc900729ac0013badd66c54dd5 |
| Deployment | 6oo6trVj7VHaneofkVFwMsJSz4Db (Dashboard URL) |
| Date / status | 2026-11-15 / Ready, Latest, Current |
| PR | #10 teacher-settings-tabs |
| Latest observed Preview | 1575b82, feature/payment-accounts-management, 2026-11-22, Ready |
| Preview branch tracking | All unassigned git branches |
| Development | CLI |
| Custom environments | 0 |
| Framework | Vite |
| Root | ./ |
| Include outside root | Enabled |
| Build/install/output/development overrides | Disabled |
| Actual build | npm run build → vite build; Vite 8.1.5 |
| Output | dist; Vercel output /vercel/output |
| Install | Automatic (npm observed in log) |
| Node project setting | 26.x; actual build runtime not logged |
| package.json engines | >=22.12.0 |
| Vercel CLI in build | 65.14.0 |
| Build region / machine | iad1 / Basic, 2 CPU, 8 GB |
| Ignored build step | Automatic |
| On-demand concurrent builds | Disabled |
| Deployment checks | None configured |
| Deployment retention | Enabled |
| Git LFS / Deploy Hooks | Disabled / none |
| PR comments / commit comments | Enabled / disabled |
| deployment_status / repository_dispatch | Enabled / enabled |
| Commit status / consolidated | Enabled / disabled |
| Require verified commits | Inherit from Team (Disabled) |

Domains: one primary domain shown in Domains; Production environment shows two additional generated addresses. No external custom domain observed. Do not assume the same hostname can be reclaimed after project deletion.

| Variable | Scope | UI sensitive marker |
|---|---|---|
| VITE_GOOGLE_OAUTH_ENABLED | Production | No |
| VITE_APP_URL | Production | No |
| VITE_SUPABASE_ANON_KEY | Production, Preview | Yes |
| VITE_SUPABASE_URL | Production, Preview | Yes |

System environment variable access enabled. Shared variables and branch overrides not independently audited. Values not captured; VITE_ values are client-visible when bundled. Never use a service-role key in frontend. Confirm Preview backend before testing; do not assume isolation.

## Supabase

Project english-classes; organization vtabashniuk; Free; main / Production; ref `zqanhujauejfaxywqckc`. Separate existing drill ref `nkfhlzuawptyzlczobvk`. Local CLI linked to Production; retain link. Local isolated Vite http://127.0.0.1:5174; .env.local unchanged during drill.

### URLs and signups

Site URL: `https://english-classes-sigma.vercel.app`

Redirect allowlist:

- `http://localhost:5173/**`
- `https://english-classes-sigma.vercel.app/**`
- `http://127.0.0.1:5173/**`

| Setting | Value |
|---|---|
| Allow signups | Enabled (admission controlled by Hook) |
| Manual linking | Disabled |
| Anonymous sign-ins | Disabled |
| Confirm email | Enabled |
| Email provider / Google | Enabled / enabled |
| Phone and other shown providers | Disabled |
| Custom providers | None shown |
| Before User Created Hook | Enabled; Postgres function `public.crm_before_user_created_hook` |
| Other configured Auth hooks | None shown, including Send Email Hook |

### Email provider

| Setting | Value |
|---|---|
| Secure email change | Enabled |
| Secure password change | Disabled |
| Require current password on update | Enabled |
| Leaked password prevention | Disabled (Pro+) |
| Min password length | 8 |
| Additional character requirements | No selection shown |
| Magic links/email OTP | Enabled |
| OTP expiration / length | 3600 s / 8 digits |

### Google provider

Enabled. Client ID present, Client Secret masked; retrieve from protected configuration/Google Cloud Console, not from Git. Skip nonce checks disabled; allow users without email disabled. Callback: `https://zqanhujauejfaxywqckc.supabase.co/auth/v1/callback`. Google Cloud Console settings and secret recoverability not independently audited. New target needs its own callback registration; separate test OAuth client recommended.

### Email delivery and templates

Custom SMTP disabled. Built-in delivery, default templates per Dashboard banner. Templates: Confirm sign up, Invite user, Magic link or OTP, Change email address, Reset password, Reauthentication. All seven security notifications shown disabled: password/email/phone changed, sign-in method linked/removed, MFA method added/removed. No custom SMTP credentials needed to reproduce current settings. Built-in email limit 2/hour; recipient/delivery restrictions must be checked before relying on delivery. No real delivery test performed.

### Sessions, rate limits and MFA

| Setting | Value |
|---|---|
| Single session per user | Disabled |
| Time-box / inactivity timeout | 0 / 0 (never; advanced settings Pro+) |
| Access token expiry | 3600 s |
| Compromised refresh token detection/revocation | Enabled |
| Refresh reuse interval | 10 s |
| Email / SMS send rate | 2/hour / 30/hour per project |
| Token refresh | 150/5 min/IP |
| Token verification | 30/5 min/IP |
| Anonymous users | 30/hour/IP |
| Signup/sign-in | 30/5 min/IP |
| Web3 signup/sign-in | 30/5 min/IP |
| Minimum email interval per user | 60 s (custom SMTP only per UI) |
| CAPTCHA | Disabled |
| TOTP | Enabled |
| MFA factors/user | 10 |
| SMS MFA | Disabled (Pro+) |
| Phone OTP length | 6 (inactive) |
| Phone verification template | `Your code is {{ .Code }}` (inactive) |
| Limit AAL1 sessions | Enabled; 15 min to verify factor when applicable |

TOTP availability does not prove enrollment or application MFA enforcement. Passkeys, OAuth Server, API exposed schemas, JWT signing-key material, role memberships and other settings outside collected scope remain unverified. Do not copy key material into documentation.

## Backup/Infrastructure source of truth

Latest confirmed V2 directory: `~/Backups/english_classes/full_2026-12-06_22-08-11.ddRd1b3q`. Local Git baseline `1575b82` with uncommitted backup changes. Do not confuse this with deployed frontend SHA. Actual JSON inventories and manifest were not supplied in the scripts ZIP; consult selected backup for exact extension versions, cron records, function versions, verify_jwt, secret names and counts. Known Edge Functions: resolve-payment-tax, refresh-finance-fx-rates, invite-student. Storage is required empty by V2 validation. Secrets values and source bundles must be secured separately.
