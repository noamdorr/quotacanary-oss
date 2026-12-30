# Changelog

All notable changes are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/), and self-host
releases use [semantic versioning](https://semver.org/).

Self-hosters: each release calls out any new environment variable or database
migration under **Upgrade notes**. Always run the migration step after updating.

## [Unreleased]

## [1.2.14] - 2026-12-30

Mac app 0.1.13. The public mirror carries the exact `mac/` source the download
was built from.

### Fixed
- Mac 0.1.13 keeps the last good balance visible when usage is unreadable or a watched balance disappears. It flags stopped checks and avoids sending new alerts from stale readings.
- Hunter accounts with shared credits show one balance. Accounts with separate limits still show searches and verifications.
- First launch opens the stack if the menu cannot open. Both setup paths show notification status and wait for your balance choices before alerting.

### Security
- Updated the web app's locked production dependencies to clear six `npm audit` findings.

### Upgrade notes
- Self-hosters: run `npm ci` after updating. No new migration or environment variable.

## [1.2.13] - 2026-11-12

Mac app 0.1.12. The public mirror carries the exact `mac/` source the download
was built from.

### Added
- Exa, read from its team credits endpoint as a USD balance. It needs an Exa service key, which Exa support turns on per team.
- The site tells search engines and share previews that QuotaCanary is a Mac app.

### Upgrade notes
- Self-hosters: run migration `102_exa.sql` to add Exa to the tool catalog.

## [1.2.12] - 2026-11-10

Comments and one site test only. The Mac app, the web app, the site and the database behave the same. The exact source of the Mac 0.1.11 download stays at tag `mac-v0.1.11`.

### Changed
- Code comments no longer carry internal decision notes.

## [1.2.11] - 2026-11-10

No changes to the Mac app, the web app or the database.

### Added
- The README and the site's download section show the Homebrew install: `brew install --cask noamdorr/tap/quotacanary`.

### Changed
- The homepage hero keeps to one plain line under the download button.

## [1.2.10] - 2026-11-10

Mac app 0.1.11. The public mirror carries the exact `mac/` source the download
was built from.

### Changed
- Muting a balance now quiets the menu bar bird too. The bird takes its color from the balances you have not muted and goes plain when they are all muted. A connection whose checks have stopped still turns it gold.

## [1.2.9] - 2026-11-08

Mac app 0.1.10. The public mirror carries the exact `mac/` source the download
was built from.

### Changed
- The window's list shows each connection's name once, with its balances joined under it. A connection with an alerting balance moves up as a whole, and Not in plan balances sit last. The menu bar panel keeps its worst-first order.
- Right-clicking a balance in the window now offers Rename, Replace key and Remove connection. Remove names the connection and says how many balances go with it.

### Fixed
- The connect form starts with no tool picked, so Connect stays greyed out until you choose one.
- The connect form no longer closes by itself a few seconds after opening.

## [1.2.8] - 2026-11-06

Mac app 0.1.8. The public mirror carries the exact `mac/` source the download
was built from.

### Changed
- A new connection with its full allowance left reads healthy: the default Warn below is 20% of the plan's cap when the plan is small. A Warn below you saved is never changed.
- The first launch opens the menu bar panel on the connect form, and opening the app again while it runs shows the window.
- The run-out time appears only after 4 readings over 6 hours, ignores a single odd reading, and is dropped when its reading is more than 2 hours old.
- The menu bar bird turns gold when checks have stopped (a rejected key, or three failed checks in a row). A failing connection keeps its failure line and lists its at-risk balances under it, marked "Old reading". Muted balances are counted and labelled.
- A long list in the menu bar panel shows a cut row and its count, and the panel fits a 13-inch display.

### Fixed
- A key typed after searching the tool list can no longer be sent to a tool the list does not show.
- A connections file the app cannot read is kept under a dated name instead of being overwritten by the next Connect. One unreadable entry no longer hides the others.
- "Offline" clears as soon as the network is back, a rejected key no longer reads healthy after a network blip, and the panel header names the last good check when every connection is failing.
- The diagnostics export no longer carries the treg organization id.

### Removed
- X is removed from the tool catalog until its usage read is confirmed free. An existing X connection stays listed and stops checking.

### Docs
- `mac/README.md` describes what the diagnostics export contains, including a failed check's vendor response.

### Upgrade notes
- Self-hosters: run migration `101_retire_x.sql`. It removes the X tool row, or sets it inactive when a connection uses it. No new environment variables.

## [1.2.7] - 2026-11-05

Mac app 0.1.7. The public mirror carries the exact `mac/` source the download
was built from.

### Changed
- The menu bar panel lists every healthy tool by name and scrolls when the list is long, instead of folding them into one link past six.

### Upgrade notes
- Self-hosters: no migration and no new environment variables.

## [1.2.6] - 2026-11-04

Mac app 0.1.6. The public mirror carries the exact `mac/` source the download
was built from.

### Changed
- The Mac window's details panel is regrouped: the selected balance first, then
  Top up and Mute alerts, then its low-balance warnings with one Save warnings
  button, then the connection's settings, collapsed by default.
- A rejected API key offers Replace key… beside the error, which opens the
  connection's settings at the key field.
- Stop monitoring and Resume monitoring left the details panel. The warnings
  checkbox turns a balance's warnings off and back on; the right-click menus
  still offer both.

### Upgrade notes
- Self-hosters: no migration and no new environment variables.

## [1.2.5] - 2026-11-04

Mac app 0.1.5. The public mirror carries the exact `mac/` source the download
was built from.

### Added
- Reechee (credit balance) joins the tool catalog on the Mac and the web.
- Settings toggle for the panel run-out time, off by default.

### Changed
- Muted balances still tint the menu bar bird. Mute now only silences
  notifications.

### Upgrade notes
- Self-hosters: one migration (100, adds the Reechee tool). Run the migration
  step after updating. No new environment variables.

## [1.2.4] - 2026-11-03

Mac app 0.1.4. The public mirror carries the exact `mac/` source the download
was built from.

### Changed
- treg connects with one API token. The Org ID field is gone on the Mac and the
  web: QuotaCanary asks treg which team the token belongs to, then reads that
  team's balance. Saved treg connections keep working unchanged.

### Upgrade notes
- Self-hosters: one migration (099, treg's connect form drops the Org ID
  field). Run the migration step after updating. No new environment variables.

## [1.2.3] - 2026-11-03

Mac app 0.1.3. The public mirror carries the exact `mac/` source the download
was built from.

### Changed
- Mac: a tight panel row drops its run-out caption before it cuts the pool
  label. The caption is still in the tooltip and for VoiceOver.

### Fixed
- Mac: connecting treg with a team name in Org ID now says the field wants the
  number from `treg org ls`, instead of blaming the token.
- PhantomBuster AI credits are reported in the dashboard's units. The API sends
  them multiplied by 10,000.

## [1.2.2] - 2026-11-02

Mac app 0.1.2. The public mirror carries the exact `mac/` source the download
was built from.

### Added
- Mac: a visible Mute button with durations (1 day, 1 week, until top-up), and
  right-click Resume monitoring. The bell means muted.
- Mac: each menu panel row shows its short run-out time.
- Site: the directory filters on seven job buckets (Email finding, People and
  company data, Verification, Scraping and proxies, Search and SEO, Sending and
  messaging, AI and media).

### Changed
- Mac: status words (Low, Critical, Empty) replace the colored dot, and the
  menu bar mark is color only.
- Mac: the panel closes when you open the window or Settings, and the Settings
  "needs attention" link scrolls to the field.
- Site: homepage hero as a Mac desktop with the live panel, re-shot Mac
  screenshots with phone exports, and trust fixes (version line, release
  provenance, a real notification capture).

### Fixed
- PhantomBuster execution time is reported in minutes. The API sends
  milliseconds, so it showed 60,000 times too much.

## [1.2.1] - 2026-10-30

A Mac download and the site that goes with it. The public mirror was synced
from this release; it carries everything since 1.2.0.

### Added
- **Signed, notarized Mac download.** [quotacanary.com/download/mac](https://quotacanary.com/download/mac)
  serves a Developer ID signed DMG (Mac app 0.1.1). The README now leads with
  it instead of "build from source".
- Mac: mute a balance until it changes, VoiceOver announcements for status
  changes, opt-in update checks against a feed hosted on the site, and a
  tool-submission issue form linked from the directory.
- Catalog: treg's own balance plus thirteen treg balance reads, with Mac twins
  for HLR Lookup, Icypeas and The Companies API (148 tools in the directory).

### Changed
- Site: Mac-first homepage pass (hero support line, feature rows, FAQ, SEO
  basics, legal pages), every external link opens in a new tab, and the
  self-host section sits below the download call to action.
- Mac: strict locale parsing for balances, pinned English relative dates, one
  shape for run-out estimates ("in ~2 weeks", "tomorrow", "empty now"), and
  shorter settings copy.

### Upgrade notes
- Self-hosters: three migrations (096 to 098, treg catalog and balance
  endpoint). Run the migration step after updating. No new environment
  variables.

## [1.2.0] - 2026-10-25

QuotaCanary is now a Mac menu bar app first. Your vendor keys stay in your
Mac's login Keychain and balance requests go straight to each vendor; there is
no account and no QuotaCanary server in the path. The hosted web app at
app.quotacanary.com was shut down on 2026-10-25. The web app source stays here
for anyone not on a Mac who wants to run their own. 34 migrations, no new env
vars - see Upgrade notes below.

### Added
- **QuotaCanary for Mac** (`mac/`), a native SwiftUI menu bar app for macOS 26
  or newer. One row per watched balance with healthy, low and dry status, a
  single "Warn below" number per balance, macOS notifications, 30 days of local
  history with burn rate and a run-out estimate, several accounts per
  provider, and opt-in signed update checks. Build it from source with
  [the Mac build instructions](mac/docs/BUILDING.md); a signed download is not
  available yet.
- A shared declarative tool catalog (`catalog/tools.json`) read by both the
  web app and the Mac app. The web app now supports 134 tools, up from 64.
- API: create, rekey, rename and remove connections (`POST /api/v1/connections`,
  `PATCH` and `DELETE /api/v1/connections/{id}`), behind a new `write` scope on
  personal tokens. Responses carry an `X-QuotaCanary-Scopes` header, and
  `GET /api/v1/pools?include=account` returns the owning account.
- A "stopped checking" alert: one alert when a connection's balance reads
  start failing, instead of silence.
- A Top up link on every row, and two-field credentials for tools that need
  them.
- A way back from the magic-link "check your email" screen when you typed the
  wrong address.

### Changed
- Each balance has one "Warn below" number, visible and editable from its row;
  Critical is derived at a third of it.
- Run-out estimates read "in 3 days" instead of a weekday name, and the
  dashboard labels threshold status and runway separately.
- Overlapping poll runs no longer race: a second `POST /api/poll` while one is
  running returns `{"outcome":"skipped","reason":"overlap"}` and sends no
  success heartbeat.
- The self-host guide now asks for a poll schedule of exactly every 15
  minutes, which the missed-run check assumes.
- Mailercheck, Email Hippo and Tomba connections get a Low default.

### Removed
- The hosted service. app.quotacanary.com no longer resolves.
- Proxycurl leaves the directory and the connect picker. Existing connections
  keep their history.

### Security
- A per-request CSP nonce replaces `'unsafe-inline'` in `script-src`.
- Narrower column UPDATE grants on `connections` and `alert_destinations`.
- Dependency security updates (Next, zod, body-parser, fast-uri).

### Upgrade notes
- **34 new database migrations (062-095; 060 and 061 were never used).** Run
  `supabase db push` (your Supabase project) or `supabase db reset` (local
  stack; wipes data) after pulling. Most add catalog tools. Two care about
  order: 065 revokes the column grants the old rekey action writes, so deploy
  the new app before applying it; 066 adds the poll lease RPCs the new app
  calls, so apply it before the app serves polls. Upgrade the app and migrate
  in one maintenance window.
- No environment variables were added or removed.
- If your poll schedule is not every 15 minutes, change it to every 15 minutes
  or expect false missed-run warnings.

## [1.1.0] - 2026-08-18

### Added
- Navigating between dashboard pages now shows a loading skeleton instead of
  a frozen screen while the next page's data loads. Static (no animation)
  when your system asks for reduced motion.
- Two optional alarms for a poll run that goes wrong, so a broken schedule
  reaches you without watching a dashboard. `POLL_HEARTBEAT_URL` makes every
  run ping an external cron monitor (Healthchecks.io and friends), with a
  failed run pinging `<url>/fail` - the only signal that survives your instance
  being down, since a run that never happens cannot report itself.
  `POLL_ALERT_EMAIL` mails the run's counts on a failed run, on a gap in the
  schedule, or on a second consecutive unhealthy run. Both are unset by
  default, and unset means silent.
- An in-app feedback and bug-report button in the dashboard header. Submissions
  are stored (rate-limited to 5/hour per user); mailing a copy is opt-in via
  `FEEDBACK_NOTIFY_EMAIL`.
- A send-test button and delivery health on each alert destination
  (webhook/Slack/email), so a broken URL or a revoked hook shows up before a
  real low-credit alert needs it.
- The public security page (`/security`) no longer requires sign-in, and is
  now linked from every place you enter a credential: the connect modal,
  onboarding, and the rekey drawer.
- A welcome email on signup, sent via Postmark.
- Clicking "Connect X" from the tool directory before signing in now reopens
  that tool's credential modal right after sign-in, instead of dropping you
  on a blank dashboard.
- Poll runs are now classified ok/degraded/failed and logged; a fully-failed
  run returns an HTTP 5xx so external cron monitoring actually notices.
- Eight acquisition-funnel events (signup started/completed, onboarding
  started/completed, connection created, first balance, alert destination
  created, tool requested) fire to Plausible when analytics is enabled. This
  sends nothing unless you've already set `PLAUSIBLE_SCRIPT_SRC`; see
  `FUNNEL_EVENTS` in `src/lib/plausible-events.ts` for exact names.

### Changed
- Sign-in is now magic-link only; the password login/signup/reset flow is
  removed. Existing password users just request a link - no migration needed,
  nothing to do on your end.
- A failed balance refresh now names the failing connection (tool + id) and
  the underlying cause in the server log. Before, the poll reported only a
  failure count, and the row's error status healed on the next successful
  poll, so an intermittent vendor failure was unattributable.
- Dashboard and marketing pages are now responsive down to mobile/tablet
  widths, with calmer ambient motion and hardened shared controls (buttons,
  dialogs, tabs).
- A failed read from the database now shows a retryable error instead of
  silently rendering as "no data" or an empty state.
- The homepage and FAQ no longer claim universal tool coverage; they show the
  real catalog count and a path to request a missing tool.
- An alert's high-water mark is now tracked per pool instead of per
  connection, so a second pool on the same multi-pool tool crossing its own
  threshold is no longer silenced by the first pool's alert.

### Fixed
- Firecrawl connections flap to an error status far less often when Firecrawl's
  credit-usage endpoint responds slowly: its timeout is now 20s (the shared
  default is 10s, which that endpoint often exceeds). Measured on the hosted
  app: roughly half of polls showed a Firecrawl failure before, 1 of 41 after.
  The endpoint can still exceed 20s, and a failed poll self-heals on the next
  one.
- Burn rate and "most at risk" ranking compared only the first and last
  reading in the trailing window, so a mid-window top-up understated burn or
  dropped a pool out of the ranking entirely. Consumption is now summed
  across every reading in the window.
- Poll and history queries were silently capped at PostgREST's 1000-row
  limit; installs with enough connections or pools past that ceiling stopped
  getting refreshed or alerted on. Both are now paginated.
- A missing `POSTMARK_SERVER_TOKEN` permanently silenced an alert instead of
  retrying once the token was configured.
- Plausible analytics is no longer loaded by default. It was hardcoded onto
  every production build regardless of self-host status, sending authenticated
  dashboard paths to a third-party origin; it's now opt-in via
  `PLAUSIBLE_SCRIPT_SRC`.
- The FAQ's collapsed answers were keyboard-focusable while visually hidden,
  and Canary Gold text on cream measured below WCAG AA contrast in one spot.
  Both fixed.
- Onboarding, rekey, and connect credential fields now carry persistent labels
  and secret-field hardening (password-manager compatibility, mobile
  autocapitalize).

### Security
- Generic webhook deliveries are now HMAC-signed per destination.
- Hardened webhook delivery to stay consistent with the address our SSRF
  guard already validated, rather than re-resolving the destination at send
  time.
- Tightened the `authenticated` role's database write permissions on `users`
  and `api_tokens` to only the columns the app itself writes.
- The rate limiter now fails closed on a misconfigured or missing RPC instead
  of open, and API tokens are capped at 10 per user, atomically.
- Added a real CSP `script-src` (previously only `frame-ancestors` was set).

### Upgrade notes
- **Ten new database migrations (050-059).** Run `supabase db push` (hosted
  Supabase) or `supabase db reset` (local stack; wipes data) after pulling.
  050 drops the dead `users.display_mode` column; 051 makes API token
  creation atomic; 052 narrows the `authenticated` UPDATE grants and adds a
  `revoke_api_token` RPC; 053 adds the poll-run metrics table; 054 restores a
  drifted `WITH CHECK` on two RLS policies; 055 adds per-destination webhook
  signing secrets; 056 moves the alert high-water mark to per-pool; 057 adds
  alert test-delivery tracking; 058 adds the welcome-email dedupe flag; 059
  adds the feedback-submissions table.
- **Four new optional environment variables** (see `.env.local.example`):
  `POLL_HEARTBEAT_URL`, `POLL_ALERT_EMAIL`, `FEEDBACK_NOTIFY_EMAIL`, and
  `PLAUSIBLE_SCRIPT_SRC`. All unset by default; unset keeps the current
  (analytics-free, silent-poll-failure) behavior.
- Password-based sign-in is gone. If you scripted around
  `/login`+password or the old signup/reset routes, switch to the magic-link
  flow - existing user rows and sessions are unaffected.
- `tsc --noEmit` now runs as a required CI step alongside `next build`, and an
  authenticated Playwright browser-smoke suite is required on `master`
  (`e2e/`, vendor-free via a mock tool adapter - no live vendor keys needed).
  Neither affects a deployed instance; both only matter if you run this
  repo's own CI.

## [1.0.6] - 2026-07-17

### Fixed
- A stale "running low" alert could fire after the balance had already
  recovered, or after a critical alert had superseded it. Both cancellation
  paths cancel the pending deliveries and close the alert event as two separate
  writes, and both discarded the first write's error: the deliveries stayed
  pending under a closed event, where nothing re-armed them and the delivery
  claim still picked them up and sent them. Cancellation now completes before
  anything can send, and `claim_due_alert_deliveries` skips canceled events
  outright, so a delivery left pending by a failed write, a crash between the
  two writes, or any future caller can no longer be delivered.
- On an install with no email and no webhook configured, a database error while
  advancing a connection's alert level created a **fresh in-app alert on every
  poll** instead of reusing the existing one. The alert event was marked
  satisfied before the level advanced, and a satisfied event cannot be reused,
  so each poll inserted a new one - roughly 96 duplicate in-app alerts a day
  while the error persisted, with every poll still reporting healthy.
- Alert dispatch no longer hides database errors from its writes. Nine writes
  discarded their error entirely; the ones that could not repair themselves on
  the next poll are fixed above, and the rest now report `alertsDegraded` rather
  than reporting a healthy poll while silently failing.
- A permanently failing webhook destination (an HTTP 404, or a URL that no
  longer decrypts) is meant to pause until you edit it. Instead it was retried
  on **every poll, forever**: each failed attempt stamped the destination's
  `updated_at`, which is the column the delivery claim reads to decide whether a
  paused delivery deserves another try. That stamp always landed after the claim
  had recorded the version it was attempting, so the pause re-armed itself on
  the next poll and a dead endpoint was re-POSTed every 15 minutes, with the
  destination's failure count climbing forever. Recording an attempt's health no
  longer touches `updated_at`, so a paused delivery now waits for a real edit,
  and editing the destination still re-arms it.

### Upgrade notes
- **New migration** (`049_claim_skips_canceled_events.sql`). No new environment
  variables. Run the migration step after updating.

## [1.0.5] - 2026-07-16

### Fixed
- A database error during alert dispatch can no longer suppress alerts. Every
  lookup in the dispatch path discarded its error, so "the query failed" and
  "the row isn't there" were indistinguishable, and absence drove decisions
  that don't retry:
  - A failed **destination** lookup was read as "no external channel is
    configured", which satisfied the alert and advanced the connection's
    high-water mark. The connection then never escalated again until its
    balance recovered and dropped a second time. This one bites self-hosted
    installs hardest: without `POSTMARK_SERVER_TOKEN` a webhook is the only
    channel, so there was nothing else left to deliver the warning.
  - A failed **event** lookup was read as "this alert is gone", recording a
    non-retryable pause that only cleared if you edited a destination.
  - A failed lookup during **recovery** skipped the cancellation, letting a
    stale low-balance warning fire against a balance that had already
    recovered.
  Failed lookups now abort the affected step and retry on the next poll. A
  failure to record a delivery result is no longer ignored either; unrecorded
  results are re-sent once the claim lease lapses, so a persistent failure
  meant duplicate alerts.
- The poll response reports `alertsDegraded` when the delivery loop cannot
  run. It previously returned `alertsSent: 0` whether it had nothing to send
  or was completely broken, so an unreachable delivery loop looked healthy.

### Upgrade notes
- No new environment variables and no new migrations. Update the code and
  redeploy.
- Recommended for every install on 1.0.4 or earlier. A single failed query
  could permanently silence a connection's alerts, and nothing surfaced it.
- Watch `alertsDegraded` in the `/api/poll` response. `true` means the delivery
  loop could not run to completion and alerts are not being delivered; the
  server log names the step that failed.

## [1.0.4] - 2026-07-16

### Fixed
- Alert delivery is now retry-safe: a transient email or webhook failure can
  no longer permanently suppress an alert. Deliveries are tracked per channel
  in a new `alert_deliveries` table and retried with capped backoff
  (15m / 1h / 6h / 24h); the connection's alert high-water mark advances only
  after at least one channel actually delivers (or immediately via the in-app
  event when no external channel is configured). Recovery cancels pending
  deliveries so stale warnings can't arrive after a balance is healthy, and a
  critical escalation supersedes pending low-level deliveries. Generic
  webhooks now carry an `Idempotency-Key` header, and Postmark requests get a
  10-second timeout.
- Burn rates and sparklines now cover the last 7 days instead of the newest
  30 raw readings (~7.5 hours at the 15-minute poll cadence). Pools that
  burned credits earlier than that showed "no burn yet" with a flat trend
  line; history is now sampled in the database (newest reading per 6-hour
  bucket) via a new `pool_history_sampled` function.

### Upgrade notes
- Run migrations `047_pool_history_sampled.sql` and
  `048_retry_safe_alert_delivery.sql` (`supabase db push`) before deploying
  this version - the dashboard and API read history through the new sampling
  function, and alert dispatch requires the delivery ledger and its two
  service-role functions.

## [1.0.3] - 2026-07-15

### Added
- BuiltWith and Keywords Everywhere balance adapters. Migrations 040 and 041
  add both tools to the catalog.
- The canary grew up: idle blinks, an occasional tail flick, an open beak and
  floating notes while singing, a wide-eyed alert pose, and X-eyed keel-over
  when a pool is empty. The dashboard hero bird now reacts to your stack's
  state - quiet when everything is healthy, singing while a warning is live.
  All of it sits still under `prefers-reduced-motion`.
- The mascot now greets you in app onboarding, on the connect success step,
  and in the empty dashboard.
- A few easter eggs for the curious: check the browser console, poke the
  homepage bird a few times, and read `/humans.txt`.

### Changed
- Dashboard polish: sparklines draw in on load, critical status dots pulse
  gently, and the connection drawer shows the pool's status pill with a
  status-colored sparkline (it was always grey before).
- Connect flow polish: the tool picker is warmer and more scannable, the
  credential form explains the read-only check more clearly, and the pending
  balance check has a small reduced-motion-safe listening cue. First-tool
  onboarding uses the same listening cue now, with a tiny alert bird watching
  the read-only check.
- The alerts page explains threshold alerts once above the list instead of
  repeating the same sentence under every connection.

### Security
- Every user mutation now carries an explicit owner filter on top of row-level
  security (defense in depth), and the service-role admin/crypto modules fail
  the build if a client bundle ever imports them.
- Host routing hardening: a spoofed `app.<something>quotacanary.com` host no
  longer classifies as the app surface, an app path requested on a raw-IP host
  redirects instead of crashing the middleware, and the email-confirm redirect
  rejects backslash paths that browsers would normalize into an open redirect.
- Alert emails escape all interpolated fields in the HTML part, and Slack
  alert payloads escape interpolated text at the mrkdwn boundary (a connection
  name could otherwise inject Slack formatting or links).
- API token scopes are now enforced: the REST API returns 403
  `insufficient_scope` and the MCP server rejects at the auth boundary when a
  token lacks the read scope. The Bearer scheme matches case-insensitively
  per RFC 7235, and token-lookup database errors are logged instead of being
  silently swallowed (auth still fails closed).
- Connect and request-a-tool inputs carry length caps, and watched credit
  pools are validated against the tool's declared pools.
- The poll route no longer returns raw database error details to the caller,
  and the email client no longer logs the Postmark response body (it echoes
  the recipient address).
- Alert destination display hints now store only the host, never secret-bearing
  webhook paths, credentials, query strings, or fragments. Migration 044
  redacts existing hints and enforces host-only values while the full
  destination URL remains encrypted.
- The retired v1 rate-limit RPC is no longer executable by `anon` or
  `authenticated`. Migration 045 reserves it for `service_role` only.

### Fixed
- Server action failures now surface in the UI everywhere (destination
  toggle/remove, mark-alert-read, alert on/off, notify mode, and the tools-page
  rename/refresh/update-key/remove) instead of being silently swallowed.
- Threshold inputs reject non-numeric and negative values instead of silently
  saving them as cleared.
- `GET /api/v1/pools` sends `RateLimit-Limit`, `RateLimit-Remaining`, and
  `RateLimit-Reset` on successful responses too, and `RateLimit-Reset` /
  `Retry-After` now report the real seconds until the window resets
  (migration 042 adds the state-returning limiter function).
- The tools page shows the same stale-adjusted connection status as the
  dashboard (a dead connection no longer reads "Active" there), and tools-page
  mutations refresh that page instead of leaving it stale.
- The dashboard row's "Get more" link is no longer nested inside the row
  button (invalid interactive nesting; keyboard and screen-reader fix).
- Marketing: skip-to-content links on the docs, privacy, and terms pages; the
  self-hosting guide's update example points at a real release tag.
- Hunter's "Get more" link now points to its current upgrade page. Migration
  043 updates existing tool catalogs.
- Dev: client components on the marketing surface hydrate again when
  previewing via `127.0.0.1` (Next 16 rejected the HMR websocket from that
  origin, which stalled hydration; `allowedDevOrigins` now covers it).

### Removed
- The Settings "Display" section. It saved a flat-vs-grouped preference that no
  screen ever read; the `users.display_mode` column stays in the schema.
- The dead `disconnected` value from the API status filter. The app never
  writes that status; filtering on it now returns 400.

### Upgrade notes
- No new environment variables.
- Six new database migrations (040-045). Run `supabase db push` (hosted
  Supabase) after pulling, or `supabase db reset` for a clean local stack
  (wipes local data):
  - 040 and 041 add BuiltWith and Keywords Everywhere to the tool catalog.
  - 042 adds `consume_api_rate_limit_v2` for accurate rate-limit headers.
  - 043 updates Hunter's top-up URL in existing catalogs.
  - 044 redacts legacy alert destination hints and enforces host-only values.
  - 045 revokes public, `anon`, and `authenticated` execution of the retired
    v1 rate-limit RPC while retaining `service_role` access.

## [1.0.2] - 2026-07-05

### Security
- Send security headers on every route: HSTS, `X-Content-Type-Options: nosniff`,
  `X-Frame-Options: DENY`, and a `frame-ancestors 'none'` CSP.
- Allowlist the `/login` notice params. Unknown or malformed values fall back to
  generic copy instead of crashing the page or echoing attacker-supplied text.
- Block IPv4-mapped IPv6 addresses in the alert webhook SSRF guard.

### Added
- Branded 404 and error pages.
- Balance history retention: each poll run prunes readings older than 90 days,
  always keeping the newest 50 per pool so sparklines and burn rates survive.

### Fixed
- Fresh installs now grant table privileges to all three Supabase roles:
  `authenticated` (migration 036) plus `anon` and `service_role` (039). Without
  them a clean self-host could sign up, but polling failed with `permission
  denied for table connections`. Hosted Supabase masks the gap with platform
  default privileges, which is why it went unnoticed.
- Vendor adapter requests now time out instead of hanging, and a response that
  is missing the balance field counts as an error, not a zero balance.
- Poll runs isolate per-connection failures and run with bounded concurrency,
  so one slow or broken vendor cannot fail the whole run. Alert webhook
  delivery gets a 10 second timeout.
- Seed parity for fresh installs: catalog backfills from migrations 009, 034,
  and 035 (topup URLs, default low thresholds) are mirrored in `seed.sql`, and
  four multi-pool tools (emaillistverify, reoon, surfe, valueserp) now declare
  their pools (037).
- Middleware redirects now carry the refreshed Supabase auth cookies, per the
  `@supabase/ssr` contract.
- Marketing site: og:image on the homepage and per-tool directory pages,
  `/docs` in the sitemap, apple-touch-icon.

### Upgrade notes
- No new environment variables.
- Four new database migrations (036-039). Run `supabase db push` (hosted
  Supabase) or `supabase db reset` (local stack; wipes data) after pulling.
  036 and 039 are required: fresh installs cannot poll without them.
- Balance readings older than 90 days are now pruned automatically (the newest
  50 per pool are always kept).

## [1.0.1] - 2026-06-22

### Security
- Harden alert webhook delivery against SSRF: destination URLs are re-validated at
  delivery time, hosts resolving to private/loopback/link-local/cloud-metadata
  addresses are blocked, and redirects are no longer followed.
- Send connected-tool API keys via a request header instead of a URL query string
  wherever the vendor supports it, so keys stop leaking into vendor logs and proxies.
- Patch dependency advisories (Next.js 16.1.6 -> 16.2.9 plus transitive fixes).

### Fixed
- Enforce the signed-in route boundary across the whole dashboard area in
  middleware, not just `/dashboard`.

### Upgrade notes
- No new environment variables or database migrations. Pull and rebuild.

## [1.0.0] - 2026-06-21

### Added
- Open-source release: public mirror, self-hosting guide, security disclosure.
- `APP_ONLY` flag for single-domain self-host instances.
- `supabase/config.toml` for a one-command local Supabase stack.

### Upgrade notes
- New optional env var `APP_ONLY` (set `true` for single-domain self-host).
- Run `supabase db push` (hosted) or `supabase db reset` (local) after pulling.

[unreleased]: https://github.com/noamdorr/quotacanary-oss/compare/v1.1.0...HEAD
[1.1.0]: https://github.com/noamdorr/quotacanary-oss/compare/v1.0.6...v1.1.0
[1.0.6]: https://github.com/noamdorr/quotacanary-oss/compare/v1.0.5...v1.0.6
[1.0.5]: https://github.com/noamdorr/quotacanary-oss/compare/v1.0.4...v1.0.5
[1.0.4]: https://github.com/noamdorr/quotacanary-oss/compare/v1.0.3...v1.0.4
[1.0.3]: https://github.com/noamdorr/quotacanary-oss/compare/v1.0.2...v1.0.3
[1.0.2]: https://github.com/noamdorr/quotacanary-oss/compare/v1.0.1...v1.0.2
[1.0.1]: https://github.com/noamdorr/quotacanary-oss/compare/v1.0.0...v1.0.1
[1.0.0]: https://github.com/noamdorr/quotacanary-oss/releases/tag/v1.0.0
