# Easy RSVP — Agent Reference

Read [the Rails engineering playbook](https://github.com/KevinBongart/rails-engineering-playbook) for
the shared guidelines covering architecture, Ruby/Rails conventions, testing,
frontend design, security, dependencies, CI, operations, documentation, and agent
workflows. Clone it as a sibling of this repository and pull before relying on
it:

```sh
git clone git@github.com:KevinBongart/rails-engineering-playbook.git ../rails-engineering-playbook
git -C ../rails-engineering-playbook pull --ff-only
```

This file records Easy RSVP's current implementation and app-specific
exceptions. When work here produces a guideline that would apply to other
applications, add it to the playbook repository rather than to this file.

Use [the codebase assessment and remediation plan](docs/CODEBASE_ASSESSMENT.md) when
assessing this repository. The playbook describes the preferred direction;
it does not mean that its preferred stack or checks are already installed here.

## Product and access model

Easy RSVP is an accountless app for creating events and collecting yes/maybe/no
responses. There are no users, households, or Devise accounts. Keep this product
model when applying the playbook's authentication and ownership guidance.

- Public event URLs use a hashid plus a title slug.
- Organizer URLs additionally carry `Event#admin_token`, generated as a UUID.
  Organizer actions must match both the event and its token.
- Public RSVP deletion checks `OwnedRsvps`: the 100 most recent RSVP hashids
  this browser created, under one session key so the 4 KB cookie cannot
  overflow. Older per-event session keys are folded into it on first read and
  deleted, so rolling back to a release that reads the per-event keys leaves
  guests unable to delete RSVPs recorded since; organizers can still remove them.
  Organizer RSVP mutations find the response through the token-authorized
  event's association.
- The cross-event `/admin/events` dashboard and the `/admin/maintenance` page
  use HTTP Basic authentication from `ADMIN_USER` and `ADMIN_PASSWORD`,
  applied by `Admin::BaseController`, which both admin controllers inherit. The separately named `Organizer*Controller` classes
  authorize event-scoped creator actions with `Event#admin_token`. An organizer
  token never grants access to the site-wide `Admin` namespace.
- Owner-approved policy: unpublished events block guest RSVP additions and
  deletions, including deletion by a guest who previously owned a response.
  Organizer editing and RSVP management remain available. Public mutations enforce
  publication before looking up or changing a response.

Never import Bon App's accepted security risks as Easy RSVP owner decisions.
Do not expose organizer links, tokens, credentials, or imported personal data in
documentation, logs, screenshots, or test fixtures.

## Current stack

Verified against the repository on 2026-09-18; the version files remain authoritative.

| Concern | Current implementation |
| --- | --- |
| Runtime | Ruby as pinned in `.ruby-version`; Rails as resolved in `Gemfile.lock` |
| Framework defaults | `config.load_defaults 8.1`, with a SHA-1 key-generator compatibility hold |
| Database | PostgreSQL 18 in CI (`cimg/postgres:18.7`); production moves from 15.1 per `docs/POSTGRESQL_UPGRADE.md`; `events_development`, `events_test`, `events_production` |
| UI | ERB, Simple Form, Bootstrap 5.3.8 |
| Assets | Propshaft, dartsass-rails, jsbundling-rails/esbuild, Turbo, Stimulus, Action Text/Trix 2.1.19; browser packages locked with npm |
| Storage | Active Storage; disk in development/test, S3 in production |
| Mail | No application email feature; Action Mailer is not loaded |
| Tests | RSpec, FactoryBot, WebMock; Rack Test by default, Selenium/headless Firefox for `js: true` system specs |
| CI/deploy | CircleCI; Dokku app `easy-rsvp`, server configured through `DOKKU_HOST` |

The modern Rails asset pipeline and Bootstrap 5 are installed. The JavaScript
bundle imports only Bootstrap's Alert and Modal plugins; the application has no
jQuery dependency. Easy RSVP's `bin/ci` runs its own eager-loading,
asset-compilation, and RSpec checks.

## Code map and domain rules

- `Event`: title/date/publication validation, Action Text `body`, public hashid/slug,
  organizer token, non-null publication and RSVP-name visibility flags, dependent
  destruction of RSVPs. Events may remain date-only or add a complete same-day
  schedule: start time, required later end time, and IANA time zone. Blank start
  and end fields remove the schedule; entering either one requires both. Bare
  hours such as `7` mean `7:00 PM`. Timed values
  are stored as UTC timestamps and rendered in their event time zone. Published
  events expose an iCalendar download; date-only entries are all-day events and
  timed entries use exact UTC instants so calendar clients can display them in
  the viewer's chosen time zone. The legacy `events.body` values were
  backfilled into Action Text before that column was removed in a later deployment.
  Missing Action Text rows are repaired during removal; divergent legacy values
  are retained in `legacy_event_body_conflicts` for explicit review.
- `Rsvp`: belongs to an event, name/response presence validation,
  `RESPONSES = [:yes, :maybe, :no]`, with non-null database columns, a nonblank
  name check, and a supported-response check validated against existing rows.
  The name is the only free-text field. When it changes, it may be at most 200
  characters (only growth past the limit is refused, so older long names stay
  editable; `maxlength` on both forms), must contain a visible character
  (zero-width and filler characters alone count as blank), may not stack more
  than 15 combining marks on a letter, and must not contain a link
  (`Rsvp::LINK`: a scheme, `www.`, or a domain with any subdomains on a
  generic TLD spammers favor or on .ru/.cn/.tk/.io/.ly; emails and other
  country domains such as .de pass because guests sign with them) or spam
  content (`Event::SpamCheck.spam_content?`: the title's content rules, not
  the formatting rules people use in their own names). The link and content
  rules read an NFKC-normalized copy without format characters, so fullwidth
  or zero-width obfuscation does not slip past; the name is saved as typed.
  The error, "Name should be just your name", does not say which rule
  matched. On the 2026-11-20 production copy these rules refused 1 of
  ~98,000 legitimate names.
- `ImageUpload`: legacy records retain old editor uploads and their Active
  Storage attachments. New editor uploads use Action Text direct uploads. The
  browser and server accept declared PNG/JPEG/GIF/WebP files from 1 byte through
  5 MB before issuing a storage URL, at a limited rate per IP (see Request
  rate limits below). Direct uploads cannot be byte-sniffed before reaching
  storage. Uploads have no owner until an event uses them;
  `OrphanedImages` deletes those no event uses (see Image cleanup below).
- Event limits: titles of at most 200 characters (`maxlength` on the inputs),
  descriptions of at most 20,000 characters of visible text
  (`Event::SpamCheck.visible_text`: markup and image payloads do not count,
  captions and pasted content attachments do), and at most 10 MB of embedded
  images per description. Images count once each: Action Text embeds by blob
  size, and images referenced only by an Active Storage URL (the former Trix
  uploader) by the size of the blob that URL's signed id resolves to; the
  submitted `filesize` is never trusted. The editor also counts images accepted
  earlier in the same multi-file drop or pick. Each limit is checked only when its field
  changes and only rejects a change that makes the value larger than before,
  so older events over a limit stay editable. Errors show under the title and
  the editor (`events/_body_error`). Direct uploads happen before the event
  exists, so the 10 MB total is also checked in the editor
  (`rich_text_controller.js`) before an upload starts; the server validation is
  authoritative.
- `EventsController`: event creation and public display.
- Spam and search indexing: event pages (public, calendar, organizer) send
  `X-Robots-Tag: noindex, nofollow` and a matching robots meta tag; the home page
  stays indexable. `UserContentLinkScrubber` keeps Action Text's default safe list
  and adds `rel="nofollow ugc noopener noreferrer"` to every rendered link; Action
  Text ignores its tag/attribute lists when a scrubber is set, so the scrubber
  carries them itself. `Event#spam_at` marks spam (`Event.spam` / `Event.not_spam` scopes) and
  `Event#spam_source`, a string enum, records who decided: `automatic` (flagged
  by the Ruby rules or Jev), `operator` (marked by an admin), or `cleared` (an
  admin said not spam). `Event::SpamCheck` runs on every
  save that changes the title or body and marks matches as `automatic`; it has
  named title and body rules tuned on the 2026-11 production snapshot (see the
  class comment). Its `non_editor_html` rule assumes the Trix editor. Public and
  RSVP routes answer `410 Gone` to guests for all spam. Organizers of
  `automatic` spam keep access and clear the mark by editing the event into
  something that passes. The code is public, so confident spammers are not
  told they were caught. `Event#confidently_spam?` (automatic, and 2+
  `SpamCheck` reasons or a Jev score of at least 0.98, computed on demand;
  `spam_verdict_hidden` keeps it true through later edits) makes the organizer
  pages look normal and serves the public page, calendar, and RSVPs normally
  to the browser that created or managed the event (`ManagedEvents`: the 20
  most recent hashids in the session, skipped during admin previews). Less
  certain flags show a neutral notice (`organizer_events/_spam_notice`) and
  stay `410` for everyone. Known limits: any other browser or script still
  gets `410`, and `RecentEventCreation` refusing the next creation reveals a
  spam verdict. `operator` marks (the `AddSpamAtToEvents` and
  `MarkMoreSpamEvents` migrations) are final and lock the organizer out with
  `410 Gone`. The `FlagUncheckedSpamEvents` migration ran the check once over
  events created before it existed. Body rules ignore only image payloads; text in figures,
  captions, and content attachments counts because Action Text renders it. The admin
  dashboard lists spam only under its Spam filter (`spam=1`) with creation
  times, badges automatic marks, and never counts spam in the stats. Each row
  has confirmed Mark spam / Not spam buttons (`mark_spam` / `mark_not_spam`),
  which call `Event#mark_as_spam!` (an `operator` mark) and
  `Event#mark_as_not_spam!`; Jev's flag is `Event#flag_as_spam!`. These spam
  commands write with `update_columns`, bypassing the save-time check,
  validations and `updated_at`, and update `RecentEventCreation` themselves.
  Not spam sets `spam_source` to `cleared` (with no `spam_at`) so automatic
  checks skip the event afterwards.
- Spam images (`Event::SpamImages`): Active Storage's blob and representation
  redirect/proxy controllers get `HidesOperatorSpamImages` prepended
  (`config/initializers/spam_images.rb`), which narrows `blob_scope` so the
  signed-id lookup itself excludes blobs embedded only in descriptions of
  `operator`-marked events: those answer 404, in the same single indexed query.
  Images of `automatic` and cleared events, blobs also attached elsewhere,
  unattached direct uploads, legacy `ImageUpload` blobs, and admin preview
  sessions are still served. Files on S3 are reached through 5-minute signed
  URLs, so a mark takes effect within minutes. Legacy `ImageUpload` images
  predate the spam wave (that uploader was removed in September 2026) and are
  never hidden.
- Image cleanup (`ImageCleanup`, `bin/rails images:purge`, daily Dokku cron in
  `app.json` with `concurrency_policy: forbid`) deletes images nothing needs:
  - `Event::SpamImages` (`Event.spam_images_expired`): embeds of `operator`
    marks older than 30 days (`spam_decided_at`, falling back to `spam_at`),
    and of `automatic` flags whose `spam_at` and the event's `updated_at` are
    both older than 30 days. Every title or description edit touches `updated_at` and re-runs the
    check, so an organizer who edits keeps the images whether the flag stays
    or goes; Jev's flag (`flag_as_spam!`) leaves `updated_at` alone, hence both columns. Cleared
    events and events edited out of spam never match, and the event is
    re-checked under its row lock before each attachment goes.
  - `OrphanedImages`: blobs older than 2 days (`GRACE_PERIOD`; direct
    uploads happen before the event is saved, and every embed on the
    2026-11 copy was attached within 14 minutes) attached to nothing but
    `ImageUpload` records, deleted with those records.
  - A blob still attached elsewhere or referenced by any description
    (`ImageReferences`) is kept; a spam embed of it is only detached. References are read from the stored
    HTML of every event except spam whose images have expired: Active Storage
    blob/representation URLs (redirect, proxy, or pre-6.1 routes, any host,
    URL-escaped signed ids, JSON-escaped slashes), `sgid` attributes, and blob
    keys. Signed ids are decoded without checking signatures, including the
    Marshal-in-envelope ids of Rails 5.2/6, so a secret change can never turn
    real references into deletions. `legacy_event_body_conflicts` bodies are
    not scanned; on the 2026-11 copy they reference no images. All
    descriptions are read once per run before any row lock (about 12 s);
    expired spam is kept by event so that, if it is marked "Not spam" or
    edited during the run, its references count again (re-checked under the
    events' row locks).
  - Each image goes in one transaction (the caller's attachment or
    `ImageUpload` rows, then the blob, its variant records, and variant blobs,
    which Active Storage would otherwise purge in a job the cron container
    never runs); stored files are deleted after the commit. The blob row is
    locked before the final "still attached?" check, and
    `active_storage_attachments.blob_id` has a foreign key (added 2026-11-20,
    after deleting 16 legacy attachments to missing blobs), so an event saved
    concurrently either is seen or fails instead of pointing at a deleted
    file; an `InvalidForeignKey` keeps the blob. A failed storage delete is
    logged with its key, counted in `failed_deletes` (not as deleted), still
    counts towards the limit, and makes the task exit non-zero. Its row is
    already gone, so no later run finds the file; the log line is the only
    record for removing it by hand.
  - Each run is recorded (`MaintenanceRun`) with what is still due
    (`due_blobs`, `due_bytes` by reason: `ImageCleanup#due`, from
    `Event::SpamImages#due` and `OrphanedImages#due`, which reuse the purge's
    queries and references; about 3.5 s on the 2026-11 copy, which had
    1,068 due). A failed storage delete marks the run failed.
  - Blast radius: at most `MAXIMUM_BLOBS_PER_RUN` (50) blobs per run, shared
    by both steps; one log line per deleted blob (id, key, byte size, reason:
    `operator_spam`, `automatic_spam`, `unattached_upload`,
    `unreferenced_legacy_upload`, or `variant`), never event content; and
    `DRY_RUN=1` runs the same transactions, rolls each back, and deletes no
    files. On the 2026-11-20 copy a dry run selected 1,062 orphaned blobs
    (228 MB: 182 unattached uploads, 880 duplicate or abandoned legacy
    uploads) and no spam images yet; an independent cross-check found none of
    them attached to or linked from a legitimate event.
- Nightly task log (`MaintenanceRun`, `NightlyTask`): the owner reads
  Honeybadger and the admin pages, never Dokku's cron output, so every
  nightly rake task wraps its work in `MaintenanceRun.record(task, dry_run:)`.
  It stores the started/finished times, `dry_run`, the outcome (`succeeded`,
  `failed` for a result whose `success?` is false or any exception, `stopped`
  for `MaintenanceRun::SafetyStop`, nil for a run killed mid-way), the
  result's `to_h` as `counts` (never event content), and an error summary
  (exception class; the message only for `SafetyStop`, which the task
  writes). Exceptions are raised again. Rows are kept a year. Honeybadger
  hears once per incident: from the first real run that fails or stops after
  one that did not, and from `NightlyTask#notify_if_overdue` (no success for
  50 hours, deduplicated by `overdue_notified_at` on the last success, or on
  the last run when none succeeded; not for a task already failing), which
  runs after every recorded run and on every admin page load. A run killed
  mid-way is not a failure; repeated kills make the task overdue, and the
  alert then says the last run never finished. A recorded run only notices
  another task overdue, so while `images:purge` is the only task, a dropped
  cron entry is noticed on an admin page load or by its Honeybadger check-in.
  A task with no runs is never overdue. A successful real
  run calls `Honeybadger.check_in` when `HONEYBADGER_CHECKIN_<TASK>` is set
  (`images:purge` → `HONEYBADGER_CHECKIN_IMAGES_PURGE`). A new task adds its
  name and description to `NightlyTask::DESCRIPTIONS` and, for readable
  counts, a branch in `Admin::MaintenanceHelper#maintenance_run_summary`.
  Both admin pages render `admin/base/_nightly_task_alert` and the Jev alert.
- Maintenance page (`Admin::MaintenanceController`, `Admin::MaintenanceReport`):
  recent runs (30 days, dry runs badged), images still due by reason as
  counted by the last `images:purge` run (`ImageCleanup#due`, the same
  queries and description references as the purge; computing it live means
  reading every description), stored files (resized copies included, unlike
  the due counts), Jev status and 7-day activity,
  spam by source over 24 hours and 7 days, clients `RecentEventCreation`
  refuses now, `legacy_event_body_conflicts` awaiting review, release
  (`GIT_REV`), Ruby/Rails/PostgreSQL versions (warning below 18 or past end of
  life), database size and largest tables, and a backup reminder. Aggregates
  only; about 15 queries, constant in data size (budgeted in
  `spec/requests/admin/maintenance_spec.rb`); 12 aggregate queries took 32 ms
  on the 2026-11 development copy.
- `Event::SpamReview` / `EventSpamReviewJob`: a second opinion from TypeSafe's
  Jev model (`TYPESAFE_API_KEY`; off when unset) for events the Ruby rules pass
  and no admin has decided on. The job is queued after commit on the in-process
  async adapter (two threads inside each Puma process; no worker process, so a
  restart can drop it), stores Jev's advertising score in
  `Event#spam_score`, and flags the event `automatic` at `THRESHOLD` (0.9) with
  `Event#flag_as_spam!`; the
  organizer clears it the same way, by editing, which queues a new review.
  Each call costs TypeSafe credits, and once they run out (HTTP 402) Jev fails
  open for every event. So a text edit always resets `spam_score` (written
  even when the loaded copy already reads nil, since a review may have landed
  meanwhile), and a job skips an event that already has a score
  (`spam_review_needed?`), so a backlog of queued reviews collapses to about
  one call per worker thread (jobs that start before any has scored all call).
  Each text version that gets reviewed still costs a call (jobs usually
  start right after their save commits), so what bounds spending is the
  organizer rate limit (below).
  Errors fail open, so `SpamReviewStatus` (one row, `id = 1`) records Jev's
  health across restarts:
  - Columns: `last_succeeded_at`, the current streak's `failing_since` and
    `consecutive_failures`, and the latest `last_failed_at` and `last_error`.
  - `last_error` is the exception class, plus the message only for
    `Event::SpamReview::Error`, which states the HTTP status. For 401, 402, 403
    and 429 it adds the standard meaning; TypeSafe documents no codes, so 402
    reads "probably out of credits". It never holds event text or the key.
  - A success is one `upsert`; a failure updates the row under a lock. Only the
    API call counts: an error writing the status is reported on its own and
    never discards a score.
  - Honeybadger (`Rails.error`) hears only about the failure that starts a
    streak, so an outage sends one notice.
  - The admin dashboard shows a red alert above the stats while Jev is failing:
    since when, the streak, the last success and error, and how many events
    have no score, flag, or admin decision (`Event.without_spam_review`) since
    the earlier of the last success and five minutes before the first failure.
    That costs one query, plus the count while failing.
  - It also shows a red alert when `config.x.spam_review_required` (production
    only) is set without `TYPESAFE_API_KEY`.

  Under a row lock, the job writes only if the masked text it sent is still the
  event's text and no admin decided meanwhile. Jev cannot be
  fine-tuned, so admin decisions teach it in context: each request lists the 10
  most recent published "Not spam" events and the 10 most recent admin spam marks,
  ordered by `spam_decided_at`, which only the admin actions set. Editing a
  cleared event's text resets it, so organizers cannot inject text into other
  reviews. "Not spam" clicks from before the column existed have no decision
  time and are never examples. Masking truncates first and uses bounded
  regexes, because it runs on untrusted text under `Regexp.timeout`. Text is masked before it leaves the app (links reduced to domains,
  emails, phones, street addresses, UK postcodes); link targets hidden behind
  anchor text are appended as domains. Jev sees the same text guests do, as
  `Event::SpamCheck` defines it (`readable_html` / `visible_text`): captions
  and the HTML stored in content attachments included, whitespace collapsed.
  Evaluated on the 2026-11 snapshot: 0.9
  flagged 5 of 11,368 legitimate events and caught 29 of 40 adversarial spam
  pages the Ruby rules missed; balanced examples removed those false positives
  without losing recall.
- `AdminPreview`: loading the Basic-Auth dashboard opens an admin session, an
  expiring flag (one day) in the encrypted Rails session cookie; no tokens appear
  in URLs. In that browser, event and organizer pages show an admin banner and
  render even when spam or unpublished, but the session never unlocks organizer
  edits, publication, or deletion. The banner offers the same Mark spam / Not
  spam buttons, posting to the Basic-Auth admin routes with a same-site
  `return_to`. "Close admin session" in the dashboard footer ends it.
- `RecentEventCreation`: at most 5 successful event creations per client per
  30 minutes, and none for 2 hours (`SPAM_BLOCK`) after creating an event
  that becomes spam, whatever decided it. The counter row records it
  (`spam_at`): at creation when the Ruby rules flag the event, by `Event`
  after save when an edit makes it spam (`became_spam?`), and by
  `RecentEventCreation.record_spam!` from the spam commands that skip callbacks
  (`Event#flag_as_spam!` for Jev, `Event#mark_as_spam!` for admin Mark spam). It sticks: deleting the event or
  editing the spam away does not lift the block, because the code is public
  and either would otherwise cost a spammer one request. Only admin "Not spam"
  (`Event#mark_as_not_spam!`, which calls `clear_spam!`) or the 2-hour expiry lifts it. A wrongly flagged organizer
  can still edit their event to clear its flag, but can't create another event
  from that IP (or IPv6 /64) for up to 2 hours. Clients are keyed by an HMAC of
  the remote IP (IPv6 reduced to its /64), never the raw address and never
  stored on the event; each row links to the event it created (foreign key
  nullified when the event is deleted) and is deleted, with the link, on the
  first creation attempt after it is 2 hours old. One query on the per-client
  index checks both rules inside a per-client Postgres advisory lock that
  serializes parallel submissions. Failed validations and refused attempts do
  not count. Both rules show the same `CREATION_LIMITED_MESSAGE` (429), which
  deliberately does not say which applied.
- Request rate limits: Rails' `rate_limit`, per client (`RateLimitedPerClient`:
  the IP address, or its /64 for IPv6), counted in
  `RateLimitedPerClient::STORE`, an 8 MB in-process
  `MemoryStore` shared by Puma's threads (one Puma process; production
  configures no `cache_store`, and the test null store would disable the
  limits). Counters reset on every deploy or restart; specs clear the store
  before each example. Limits, measured on the 2026-11-20 production copy:
  public RSVP creations and deletions, 200 per 10 minutes across all events
  (the busiest legitimate event took 182 in 10 minutes, so even a whole room
  on one shared address passes); direct uploads, 20 per 10 minutes and 60 per
  day, counted whether accepted or not (no legitimate event embeds more than
  2 images); organizer event saves and publish toggles, 30 per 10 minutes and
  100 per day across all events, counted before the token is checked (each
  text edit queues a paid Jev review; the burst limit is a save every 20
  seconds, far above an organizer fixing typos, and the daily cap bounds one
  address to 100 reviews a day). Refusals are 429 with a neutral "Please try
  again later." message: a page (`application/rate_limited`, rendered by
  `RateLimitedPerClient#render_rate_limited` with the controller's
  `LIMITED_MESSAGE`) for RSVPs and organizer saves, JSON `{ error: }`
  for uploads, which `rich_text_controller.js` recognizes by status and
  explains under the editor. Organizer RSVP edits, viewing, and deletion are
  token-gated and not limited, so an organizer can clean up a flood. Admin
  sign-ins are not limited: `ADMIN_PASSWORD` must be a long random secret.
- Browser policies: an enforced Content Security Policy
  (`config/initializers/content_security_policy.rb`) and a `Permissions-Policy`
  header (`config/initializers/permissions_policy.rb`; Rails' DSL still sends
  the obsolete `Feature-Policy`). Scripts load only from our bundle: no inline
  scripts or `on*` attributes, no eval. Style elements need the per-response
  nonce from `csp_meta_tag` (Trix and Turbo insert one at load); style
  attributes stay allowed because Trix reads them to keep pasted formatting.
  Images allow `https:` because descriptions hotlink remote images (19
  legitimate events on the 2026-11 copy) and Trix keeps pasted ones; direct
  uploads may connect only to the production bucket's path-style URL.
  `spec/system/content_security_policy_spec.rb` records every violation in
  Firefox through a WebDriver BiDi preload script and fails on any.
- `OrganizerEventsController`: organizer display, editing, deletion, publication.
- `RsvpsController`: public response creation and session-owned deletion.
- `OrganizerRsvpsController`: organizer response editing/deletion.
- `Admin::EventsController` / `Admin::EventStats`: dashboard listing and stats.
  Owner-approved rule: yearly/monthly counts and projections measure event creation
  using `created_at`, independent of scheduled `date`. Monthly numeric counts are
  computed once per presenter and formatted for display. The dashboard uses
  server-rendered 160 × 20 SVG sparklines with CSS hover/focus tooltips (no chart
  JavaScript). The yearly chart includes a separate actual point through today
  before its dashed December 31 projection. The monthly history ends with a dashed
  current-period projection;
  the current-month chart shows cumulative daily counts followed by a dashed
  forecast. Projections use the average per elapsed calendar day, including today,
  and account for month/year length. Missing periods are zero-filled. Monthly
  history includes 12 completed months plus the current projection. The all-time
  total includes the oldest creation date; current-year and current-month counts
  and projections are visible beside their charts. These statistics exclude spam;
  a last row reuses a second `Admin::EventStats` over `Event.spam` for the same
  monthly history and month-end projection of spam events (one grouped query),
  drawn as a red (`admin-sparkline-danger`, Bootstrap `$danger`) sparkline. Jev's
  score has its own monospaced column after the organizer link. The event list reports and can
  filter on persisted Action Text embeds using a correlated SQL query rather than
  loading attachments per event, and can filter to events with a specific time.
Use `db/schema.rb` and `config/routes.rb` for exact constraints and paths.
Keep controllers focused on HTTP; share repeated event-ID parsing and access
rules only after their different authorization boundaries are covered by tests.

## Validation and operations

Run `bin/ci` for all local CI checks or `bundle exec rspec` for the full suite.
Specs refuse any database but a local `events_test` or `events_test_<suffix>`;
parallel checkouts each set their own with
`DATABASE_URL=postgresql:///events_test_<suffix>`.
The full suite includes headless Firefox. Use `bundle exec rspec --tag ~js` for
fast checks and `bundle exec rspec spec/system/javascript_smoke_spec.rb` for
passing Firefox smoke flows. The database pull specs run without
booting Rails: `bundle exec rspec spec/lib/production_database_pull_spec.rb`.
For autoloading changes, run `RAILS_ENV=test bin/rails zeitwerk:check`.
CircleCI installs Firefox/geckodriver, creates and loads the test database, then
runs `bin/ci`. JUnit results and failure screenshots are retained. Bundler-audit,
Brakeman, Rails Omakase with the idiomatic-rails cops, the idiomatic-rails
dead-code check, ERB Lint, ESLint, and Stylelint run before the application
checks. Dead-code exemptions live in `.idiomatic-rails.yml`; each names the
caller the scan cannot see, and an entry that stops being needed fails the check.
The frontend linters use their upstream recommended rules without a
project-specific house style or generated suppression file. `npm audit` covers
shipped dependencies only (`--omit=dev`): development-only lint tooling never
reaches production and must not block deploys on advisories without a fix.

Before merging a substantive pull request, have a context-isolated agent
independently review the final diff against `origin/main` and these repository
instructions. Give the reviewer the acceptance criteria and final diff without
the implementing agent's reasoning, then resolve or explicitly disposition
material findings. Trivial automated dependency bumps limited to manifest and
lockfile version changes may rely on normal dependency review and passing CI;
require independent review when a bump includes conflicts, application or
configuration changes, migrations, security-sensitive behavior, or unexplained
failures.

Preserve review iterations in open pull requests. Make every material response
to review feedback a new commit so its incremental diff remains visible. Do not
amend, squash, force-push, or rebase away earlier PR commits unless the owner
explicitly requests rewritten history. Prefer merging the updated target branch
when synchronization is necessary; the repository's final merge policy may still
squash the completed PR.

Use factories, transactional data, and block-scoped time travel. The harness
supplies synthetic dashboard credentials and blocks external Ruby HTTP with
WebMock, allowing localhost for WebDriver. Active Storage uses a dedicated
temporary disk directory, and jobs use the test adapter.
System specs default to Rack Test; add `js: true` only for browser behavior.
Firefox specs enable real CSRF protection and restore the setting afterward.
Propshaft resolves development assets from current source. The development asset
regression boots that environment separately and checks stylesheet delivery
without accessing application data.
Trix smoke specs use the real editor and native file-drop events, with real local
upload/download requests. They also cover Turbo validation responses and modal
snapshot cleanup. Never replace them with a stubbed successful upload.

All 19 original pending regressions are fixed; the suite has no pending examples.
Do not add pending markers for new failures without reproducing and documenting
the defect. Regression expectations must continue to execute after fixes. No application services exist under `app/services` today; the
production-database utility and command runner are unit-tested under `spec/lib`.

`bin/dev` runs the Rails server plus Dart Sass and JavaScript watchers through
Foreman. SCSS changes compile automatically and Propshaft serves their new
fingerprint on refresh; normal development never needs manual asset clean,
clobber, or build tasks. Development uses a process-specific manifest path so
precompiled output left by local CI cannot override current source. Development uploads and imported
`amazon` blobs resolve to local disk under
`storage/development`. Imported images require a separately authorized local
file copy; no remote fallback exists. Ordinary tests use local storage. Do not exercise external side effects without the
user's authorization.

`db:pull_production` exports production over SSH and replaces only local
`events_development` after confirmation and a validated backup. Its usage and
recovery files are documented in the [README](README.md). Adding or testing its
code is separate from running an actual production import.
`db:backup_production` uses the same guarded export path to create a timestamped
archive under ignored `db/backups/` without changing either database. It checks
the archive catalog and reads the complete archive, then encrypts it to
`BACKUP_GPG_RECIPIENT` (checked with a test encryption to `/dev/null` before
the server is contacted). Only `easy-rsvp-production-<timestamp>.pgdump.gpg` is kept; the
plaintext lives in an owner-only `easy-rsvp-plaintext-*` directory removed in a
block-form `Dir.mktmpdir`. `db:restore_production_backup` (`BACKUP=path`,
default newest) decrypts one the same way and reuses the pull's guarded
replace-and-rollback path. Only a disposable restore drill proves usability;
require that drill before destructive use.
These tasks use the newest installed PostgreSQL client tools (`PG_BIN`
overrides), because `pg_restore` cannot read archives from a newer `pg_dump`.
The production major-version upgrade is an owner-run procedure in
[docs/POSTGRESQL_UPGRADE.md](docs/POSTGRESQL_UPGRADE.md); agents never run its
Dokku commands.

Production and staging database access has a stricter boundary. An agent may
pull either database only by invoking a dedicated, repository-owned, guarded
Rake task, and only when the user explicitly authorizes that specific pull.
`db:pull_production` and `db:backup_production` are the only approved production
database interfaces. `db:restore_production_backup` reads only local files but
replaces `events_development` with production data, so it too needs the user's
explicit authorization for each run. A staging pull is prohibited unless an equivalent guarded
task exists in the repository. Never
reproduce or bypass a pull task's internals: do not invoke `ssh`, `scp`, `pg_dump`,
`psql`, Dokku commands, or a remote database connection directly, even for
read-only inspection. If the task cannot provide required information, ask the
user to provide it.

Never commit, push, or deploy automatically. CircleCI deploys successful `main`
builds, so a push to `main` has a production side effect.
Deploy jobs share a CircleCI `serial-group`, so they run one at a time; when a
newer `main` pipeline is waiting or deploying, older queued deploys are skipped
("not run"). The deploy skips documentation-only changes by diffing against the
revision Dokku reports (`git:report --git-sha`) and deploys if that is unknown.

Trix and the matching Action Text JavaScript are locked npm dependencies and
loaded through the jsbundling-rails entry point, following the Rails generator's
Node-bundling path; do not add a separate application Trix build. Propshaft
handles digests and Subresource Integrity, esbuild compiles JavaScript, and
dartsass-rails compiles Bootstrap and application SCSS.
The Node buildpack runs before the Ruby buildpack in `.buildpacks`; keep that
order. `bin/ci` installs and audits the locked npm graph, then uses Rails'
`assets:precompile` hooks to build browser dependencies and fingerprint CSS.
Node 24 is selected by
`.node-version` locally and `package.json` during buildpack deploys.

Application log formatters and Honeybadger notice callbacks redact organizer URL
segments and UUID-shaped credentials, including in breadcrumbs; `body` and `name`
are filtered parameters. Scout trace URIs are redacted the same way and Scout's
error service is off. Honeybadger session reporting and Insights are disabled. Dokku's `app.json` postdeploy task reports its injected `GIT_REV`
and fails visibly on missing configuration or notification errors. See
`docs/ORGANIZER_LOG_PRIVACY.md` for proxy rollout; application redaction alone
does not establish production proxy/log-collector privacy.
