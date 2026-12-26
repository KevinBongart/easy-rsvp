# Easy RSVP

An accountless app to organize events and invite people.

Read more: https://www.kevinbongart.net/projects/easy-rsvp.html

## Development

Use Ruby from `.ruby-version`, Node from `.node-version`, and a running local
PostgreSQL server. CI tests against PostgreSQL 18 (`cimg/postgres:18.7`); use
PostgreSQL 18 locally too (`brew install postgresql@18`):

```sh
test -e .env || cp .env.sample .env
bin/setup
```

`bin/setup` installs the Ruby and npm dependencies, prepares the database, and
starts `bin/dev`. Pass `--skip-server` when only preparing the checkout. No seed
data is required. Development uploads use `storage/development` and do not need
S3 credentials.

The event creation and RSVP flows need no environment configuration locally.
Set both `ADMIN_USER` and `ADMIN_PASSWORD` to use the site-wide dashboard at
`/admin` (which opens `/admin/events`). The application does not send email.

## Product and access rules

Easy RSVP has no accounts. A published event has a public URL for guests and a
separate organizer URL containing a secret token. Anyone with the organizer URL
can edit or publish the event and manage all its RSVPs; that token does not grant
access to the site-wide dashboard.

Guests can delete only RSVPs created in their current browser session (its 100
most recent). When an event is unpublished, its public page is unavailable and
guests cannot add or delete RSVPs, including ones their session previously
created. Existing RSVPs are preserved. The organizer can still edit the event
and its RSVPs, and republishing restores public access. Deleting an event
through its token-authorized endpoint also deletes its RSVPs, although the
current interface does not expose an event-deletion control.

Events are date-only by default. A disclosure reveals optional start, end, and
browser-detected IANA time-zone fields. Entering either time requires both; a bare
hour such as `7` means `7:00 PM`. Clearing both times removes the schedule, and
both times must be on the event date.
Every published event offers an `.ics` download. Date-only events become all-day
calendar entries, while timed events use exact UTC instants for consistent
display in each calendar user's chosen time zone.

The HTTP Basic-authenticated dashboard shows creation-date statistics; an
event's scheduled date does not affect those charts. Its event list shows
attachment count and stored size, can show only events with attachments, and can
show only events with a specific time. It can sort by ID, RSVP count, or
attachment size.

## Configuration

The checked-in `.env.sample` contains the settings commonly needed for local
development and operations. Keep secrets in an untracked `.env` locally and in
the deployment environment in production.

| Setting | When it is needed |
| --- | --- |
| `ADMIN_USER`, `ADMIN_PASSWORD` | Both are required to open the site-wide dashboard. |
| `S3_ACCESS_KEY_ID`, `S3_SECRET_ACCESS_KEY` | Production Active Storage access; development and tests use disk. |
| `S3_BUCKET` | Required in production: the Active Storage bucket, with no default. Production refuses to boot (and to precompile assets) while it is unset or blank. Direct uploads and the Content Security Policy follow it. Development and tests use disk and don't need it. |
| `HONEYBADGER_API_KEY` | Production exception reports and postdeploy markers. |
| `DOKKU_HOST` | CircleCI deploys and the guarded production database tasks. |
| `DOKKU_PG_SERVICE` | Production database backup/import tasks only. |
| `BACKUP_GPG_RECIPIENT` | GPG key that encrypts `db:backup_production` archives; local only. |
| `PG_BIN` | Optional PostgreSQL client directory when automatic discovery is unsuitable. |
| `FIREFOX_BINARY` | Optional nonstandard Firefox path for browser specs. |
| `SCOUT_APM_API_KEY` | Optional Scout APM reporting in production. |
| `RAILS_YJIT=false` | Optional production override to disable Rails' default YJIT. |

Dokku supplies database connection and revision values during deploys. The app
has no `DOMAIN` setting: absolute public and organizer links use the host and
scheme of the current HTTPS request. Calendar downloads use the canonical
production origin configured in `config/environments/production.rb`. Configure
that origin and the Dokku/nginx hostname together if the public domain changes.

## Tests

Install Firefox and geckodriver alongside the bundled test gems. On macOS,
Firefox may be installed as `/Applications/Firefox.app`; `FIREFOX_BINARY` can
select another installation. geckodriver must be on `PATH` (for example through
Homebrew). CircleCI installs both with its browser-tools orb.

Prepare the local test database on first setup:

```sh
RAILS_ENV=test bin/rails db:create db:schema:load
```

Run the same checks as CircleCI (Bundler-audit, Brakeman,
Ruby/ERB/JavaScript/SCSS linting, Rails eager loading, asset compilation, and the
entire randomized RSpec suite, including headless Firefox):

```sh
bin/ci
```

Useful focused commands:

```sh
bundle exec erb_lint --lint-all               # all ERB templates
bundle exec idiomatic-rails-dead-code         # methods and constants only specs reach
npm run lint:js                               # application JavaScript
npm run lint:scss                             # application SCSS
bundle exec rspec --tag '~js'                 # fast model/request/feature/unit tests
bundle exec rspec spec/system/javascript_smoke_spec.rb  # passing Firefox smoke flows
bundle exec rspec --tag js                    # all Firefox smoke and failure-recovery specs
bundle exec rspec --seed 18467                # reproduce a full-suite ordering
```

The suite has no pending regressions and covers models,
presenter units, HTTP requests, independent
organizer/guest sessions, database import/backup utilities, Rack Test form flows, and
real browser interactions. Firefox actually drops a PNG into Trix, submits it
through Active Storage's direct-upload endpoint, waits for the returned image to load, saves it with
an event, reloads the public page, and edits text while preserving the image.
Clipboard, RSVP-again, Bootstrap modals, Turbo validation responses, modal cache
cleanup, and Turbo deletion also have smoke coverage. Firefox specs enable real
CSRF protection, including for uploads.
Propshaft resolves current source in development, so local CI precompilation cannot
leave it serving stale styles or scripts. Restart an already running development
server after changing environment configuration (`bin/rails restart` for Puma).
Admin chart coverage checks real Firefox hover/focus tooltips, navigation, empty
data, and narrow layouts, alongside unit tests for projections and chart scaling.
Request-level performance regressions keep query counts and warmed server response
budgets bounded for the homepage, event creation and display, organizer views and
updates, RSVP creation, and the site-wide dashboard. Ordinary paths have a 100 ms
request ceiling, while rendering 100 public or organizer RSVPs has 150 ms and
300 ms respectively. The 1,000-row dashboard has 1,200 ms; separate SQL and
database ceilings remain much lower. These are local/CI regression tripwires
rather than production capacity benchmarks.

Tests require local `events_test`. They use synthetic dashboard credentials,
transactional records, a temporary disk storage directory removed after the
suite, test jobs, and WebMock to reject external Ruby HTTP requests.
WebDriver's localhost traffic is allowed. No production imports or real S3
operations are part of the suite.

All 19 original pending expectations now pass. Guest RSVP additions/deletions are
blocked on unpublished events while organizer editing remains available. Dashboard
counts and projections use creation dates. The editor and direct-upload endpoint
accept declared PNG/JPEG/GIF/WebP files between 1 byte and 5 MB; failed Trix
uploads show an error and permit another attempt. The editor also refuses an
image that would take the description's images past 10 MB in total, and saving
enforces that total, a 200-character title, and 20,000 characters of visible
description text. Each limit applies only when its field changes and never
blocks an edit that does not make an older event worse. Because files upload directly
to storage, the endpoint can enforce declared metadata and signed upload length
but cannot inspect the bytes before issuing the storage URL. If organizer-link
email delivery is ever restored, it should be designed and verified as a new
feature rather than relying on the removed legacy implementation.

The RSVP migrations enforce supported response values with a validated PostgreSQL
check constraint. An aggregate review of the production-derived development data
found no invalid responses, so validation required no data cleanup or coercion.

The admin dashboard shows the all-time total with its earliest creation date,
current-year count and projection, and current-month count and projection alongside
three compact blue charts: annual counts, the last 12 completed months plus this month,
and this month's running daily total. Solid lines show actual counts; dashed
segments show extrapolations at the current average per calendar day (including
today). Hover, tap, or keyboard-focus a point for its count; the current endpoint
of the monthly history includes both the actual count so far and the estimated final total.
The yearly chart has separate points for this year's actual count through today
and its December 31 projection, connected by a dashed segment.
A fourth row charts spam events per month the same way, in red, with this month's
count so far and extrapolation; the other statistics exclude spam.
These are server-rendered SVGs with CSS tooltips and no charting dependency.

`bin/ci` writes JUnit results to `tmp/test-results/rspec.xml`. Failed system tests
save screenshots under `tmp/screenshots/`; CircleCI retains both. CircleCI deploys
successful `main` builds to Dokku. The app exposes Rails' lightweight `/up`
health endpoint, which Dokku must successfully probe before switching production
traffic to a new web container. After that switch, the `app.json` postdeploy task
reports Dokku's exact `GIT_REV` to Honeybadger. The task fails
visibly when its configuration or request fails, so a missing deploy marker
cannot be mistaken for success. The `app.json` `cron` entry has Dokku run
`bin/rails images:purge` daily at 04:17 server time (UTC) in a one-off
container. It deletes images embedded in spam 30 days after an operator mark,
or after an automatic flag on an event nobody has edited since, and images no
event uses (uploads never saved into an event, legacy uploads no description
links to) once they are two days old. A run deletes at most 50 images and
prints one line per deleted blob (id, key, bytes, reason) and a summary of
counts; it never prints event content. Blobs something else still uses are
only detached. If a stored file can't be deleted, the task logs its key and
exits non-zero. Preview the next run without deleting anything with
`dokku run easy-rsvp env DRY_RUN=1 bin/rails images:purge`, and run it by hand
without `DRY_RUN`. Every run, dry runs included, is recorded for a year and
shown on the admin Maintenance tab (`/admin/maintenance`, next to Events).

The Maintenance tab shows, without any event content or guest names: each
nightly task's last success, last run, and runs of the last 30 days in plain
words; how many images are still due for deletion by reason, with their size
and the nights left at 50 a night (counted by each run, since that means
reading every description); stored files, resized copies included; Jev's status and the last 7 days of
scores and flags; spam created in the last 24 hours and 7 days; clients
currently refused event creation; legacy description conflicts awaiting
review; the deployed release, Ruby, Rails, and PostgreSQL versions with a
warning below 18 or past end of life; and the database size and largest
tables. Both admin pages show
a red alert when a nightly task's last run failed or was stopped, or when no
run succeeded for 50 hours (for example, its cron entry was lost, or runs keep
being killed mid-way). Honeybadger gets one notice per incident: from the
first failing run, or from the first admin page view that finds a task
overdue. Each nightly task's run also checks the other task, so one dropped
cron entry is reported the next night; if both stop, or the whole app is
down, nothing in the app notices.

Recommended: to be emailed even then, create one check-in per task in
Honeybadger (Check-Ins, schedule "every day", a grace period of a few hours)
and set their ids on Dokku:
`dokku config:set easy-rsvp HONEYBADGER_CHECKIN_EVENTS_ARCHIVE=<id> HONEYBADGER_CHECKIN_IMAGES_PURGE=<id>`.
Each successful real run then reports in; the Maintenance tab shows whether
each variable is set.

A second `cron` entry runs `bin/rails events:archive` daily at 03:47 UTC, before
the image cleanup. It archives events whose date and creation are both more than
a year old, and any event created more than five years ago whatever its date
(a backstop for dates mistyped far in the future): the title becomes "Archived event", the description a fixed
sentence, and every guest name "Archived RSVP", while responses, dates, and spam
state stay, so the admin statistics do not change. Embedded images are detached
and deleted by the following `images:purge` runs (at most 50 images a night,
shared with spam and orphan cleanup). Guests following an old link get a
"This event has been archived" page (410 Gone); the organizer link shows only
the yes/maybe/no counts. A run archives at most 500 events, one transaction
each, and is recorded on the Maintenance tab, which also shows how many events
are still due. Before archiving anything, the run checks every event its query
picked against the rule again, in Ruby; if any is not due, it archives nothing
and is recorded as stopped, which shows the red alert and notifies
Honeybadger. An event whose organizer moved its date since is skipped. Preview
a run with `dokku run easy-rsvp env DRY_RUN=1 bin/rails events:archive`. Events
that fail mark the run failed; each is reported to Honeybadger by id and
exception class only, never the exception's message, and retried the next night. Archiving does not reach old database backups,
Honeybadger, Scout, or server logs.

Bundler-audit, Brakeman, and Rails Omakase are
gates in `bin/ci`. Pull requests that change
only Markdown files or files under `docs/` skip the expensive application checks.
A documentation-only commit on `main` also skips the production deploy.

## Back up the production database

Create a private, timestamped, GPG-encrypted PostgreSQL archive and download it
to the ignored `db/backups/` directory:

```sh
bin/rails db:backup_production
```

The task requires `DOKKU_HOST` and `DOKKU_PG_SERVICE`, using the same settings
as the development database import below, plus `BACKUP_GPG_RECIPIENT`: the
fingerprint (preferred) or email of a public key in your GPG keyring, such as
your own. Encrypting needs only the public key, so making a backup never asks
for a passphrase. Before contacting the server, the task makes a test
encryption, so a missing, expired, revoked or untrusted key stops it early.
Set all three in your untracked `.env`, or inline:

```sh
DOKKU_HOST=root@your-dokku-host DOKKU_PG_SERVICE=your-service-name \
  BACKUP_GPG_RECIPIENT=YOUR_KEY_FINGERPRINT bin/rails db:backup_production
```

It creates a temporary export on Dokku and removes it after downloading it to an
owner-only `db/backups/easy-rsvp-plaintext-*` directory. It checks the archive
catalog and reads the complete archive with `pg_restore`, encrypts it to the
recipient, deletes the plaintext directory (also on failure or Ctrl-C), and
publishes `db/backups/easy-rsvp-production-<timestamp>.pgdump.gpg` with mode
`0600` through a reserved partial file. Remote cleanup failure makes the task
fail and reports the exact remote path. Only a hard kill (`kill -9`, power loss)
can leave a plaintext directory behind; the next backup or restore warns about
it, and you should delete it. The task does not change either the production or
development database.

The laptop copy is not a backup on its own: copy the `.pgdump.gpg` files
somewhere else too (an external drive or cloud storage). They are useless
without your GPG secret key, so back that key up separately.

To restore the newest encrypted backup into local `events_development` (GPG asks
for your passphrase), with the same guards, sanitizing and all-or-nothing replacement as
the import below:

```sh
bin/rails db:restore_production_backup
bin/rails db:restore_production_backup BACKUP=db/backups/easy-rsvp-production-20261125T120000Z.pgdump.gpg
```

The decrypted copy is deleted, but the previous development data stays
unencrypted, as it was, in `tmp/database_backups/easy-rsvp-development-before-*.pgdump`;
delete it once the restore is verified.

To inspect or restore an archive by hand, decrypt it on the fly:

```sh
gpg --decrypt db/backups/easy-rsvp-production-<timestamp>.pgdump.gpg | pg_restore --list
gpg --decrypt db/backups/easy-rsvp-production-<timestamp>.pgdump.gpg \
  | pg_restore --no-owner --no-acl --dbname=some_disposable_database
```

These checks catch truncation and archive read errors, but only a successful
restore proves that a backup is usable. Before an irreversible migration,
restore the new archive into a disposable local database and inspect the data.

## Upgrade production PostgreSQL

Follow [the PostgreSQL upgrade runbook](docs/POSTGRESQL_UPGRADE.md) to move the
Dokku PostgreSQL service to a new major version. It starts with
`bin/rails db:backup_production` and keeps the old service for rollback.

## Refresh development data from Dokku

Stop local Rails servers/consoles holding database connections, and ensure
`events_development` exists (`bin/rails db:create` on first setup). You need SSH
and SCP access to the Dokku server, plus `pg_dump`, `pg_restore`, `dropdb`,
`createdb`, and `psql` from the production PostgreSQL major version or newer: `pg_restore`
cannot read an archive made by a newer `pg_dump` ("unsupported version in file
header"). Both tasks use the newest installed Homebrew `postgresql@N` or
`/usr/lib/postgresql/N` tools before falling back to `PATH`.

Set `DOKKU_HOST` to the SSH destination and `DOKKU_PG_SERVICE` to the linked
Dokku **PostgreSQL service** (which can differ from the app name). Both are
required and can be set in your untracked `.env`:

```sh
DOKKU_HOST=root@your-dokku-host DOKKU_PG_SERVICE=your-service-name bin/rails db:pull_production
```

The task prompts you to type `events_development`. It refuses other database
names, non-development Rails environments, and remote destination hosts. It
exports production to a temporary file on Dokku, copies and validates the dump,
and backs up and validates the existing development database. It restores
production into a separate `events_development_import` database, sanitizes it
there, and only then gives it the development name. If anything fails, or you
press Ctrl-C, the import is dropped and `events_development` is unchanged. Close
the server, consoles and database clients first: PostgreSQL does not replace a
database in use.

Sanitizing (`DevelopmentDataSanitizer`) replaces event titles, descriptions and
guest names with made-up ones, gives every event a new id and new public and
organizer links so that none opens the real event, and deletes uploads and client digests. Dates,
time zones, responses and spam decisions stay real, so do not share the result.
It refuses a database holding a table or column that
`lib/development_data_classification.rb` does not cover. To sanitize a copy
imported by an earlier version of this task, run
`bin/rails db:sanitize_development_data` before the next pull, which otherwise
keeps that copy as the pre-import archive.

| Setting | Purpose |
| --- | --- |
| `DOKKU_PG_SERVICE` | Required linked PostgreSQL service name; no guessed default |
| `DOKKU_HOST` | Required SSH destination, e.g. `root@your-dokku-host`; no default |
| `PG_BIN` | Directory containing PostgreSQL tools, overriding the newest-version discovery |
| `CONFIRM_PULL_PRODUCTION` | Set to exactly `events_development` for an intentional noninteractive replacement |

Also set `DOKKU_HOST` in CircleCI project environment variables before deploying.
The deploy job uses its hostname portion and connects as the `dokku` user; the
import task uses the full SSH destination.

Configure `HONEYBADGER_API_KEY` in the Dokku app environment before merging a
deployment that includes monitoring. A key in the local `.env` configures only
local processes and is not copied to Dokku. Honeybadger error reporting is
disabled in development and test; production reports exceptions without session
data or Insights telemetry. Organizer-token URL segments and UUID-shaped values
are scrubbed from application logs, Honeybadger notices and breadcrumbs, and
Scout trace URIs. Event descriptions and guest names are filtered parameters.
Scout's own error reports are off, so Honeybadger is the only error tracker.

Rails enables YJIT in production. If its memory overhead is unsuitable for the
Dokku host, set `RAILS_YJIT=false` on the app and restart it; the application
will boot without enabling YJIT. Removing the setting restores the Rails default.

The production database is only exported. The remote temporary dump is removed
after copying; a cleanup failure is reported. The local export is deleted when
the task ends. Only a hard kill (`kill -9`, power loss) can leave it behind, in
`tmp/database_backups/easy-rsvp-plaintext-*`, or leave an
unsanitized `events_development_import` database; the next run warns about the
first and drops the second. The pre-import local
archive remains under ignored `tmp/database_backups/`, with directory mode `0700`
and archive mode `0600`. It holds real user data if the replaced database did, so
delete it once the import is verified.

After importing, apply any pending local migrations with `bin/rails db:migrate`.
This task copies database rows only, without uploads. In development, `amazon`
blobs from an older import resolve to local disk. Never fall back to S3 for
missing local files. Unknown storage service names fail closed.

The import tests use fake commands and never access Dokku or replace a database:

```sh
bundle exec rspec spec/lib/production_database_pull_spec.rb
```

## Engineering and assessment

- [Rails engineering playbook](https://github.com/KevinBongart/rails-engineering-playbook) — shared across repositories, cloned as a sibling directory
- [Current application and agent reference](AGENTS.md)
- [Codebase assessment and remediation plan](docs/CODEBASE_ASSESSMENT.md)

## Assets and editor

The application uses the standard Rails 8 asset stack: Propshaft for digests and
delivery, dartsass-rails for Bootstrap and application SCSS,
jsbundling-rails/esbuild for JavaScript, Turbo for navigation, and Stimulus for
small interactions. The layout loads integrity-protected CSS and JavaScript with
`data-turbo-track="reload"`, so Turbo reloads the page when either compiled asset
changes.

Action Text owns event descriptions, Trix integration, rendering, and Active
Storage direct uploads. Trix 2.1.21 and the matching Rails Action Text JavaScript
are locked npm dependencies and imported by the application entry point, as the
Action Text generator does for Node-bundled Rails apps. There is no custom Trix
download or build script.
The original `events.body` values were migrated into Action Text before the
legacy column was removed in a later deployment. That removal backfills any
missing Action Text rows and preserves divergent cutover values in
`legacy_event_body_conflicts` for explicit review.
Rich-text images render from their original blobs, so production does not need
ImageMagick or libvips for this feature.
Bootstrap 5.3.8 is built from its locked npm package. The JavaScript bundle
imports only the Alert and Modal plugins used by the app and is minified for
delivery. Bootstrap's required Popper peer remains locked but is excluded from
the bundle because neither plugin uses it. jQuery and the old vendored
JavaScript copies are gone.

Run `npm ci` after checking out or updating the lockfile. Use `bin/dev` for local
development; it starts Rails plus the Dart Sass and JavaScript watchers. Saving
an SCSS file rebuilds the stylesheet automatically, and Propshaft serves its new
fingerprint on refresh. Normal development never requires `assets:clean`,
`assets:clobber`, or a manual Sass build. Development deliberately ignores any
precompiled manifest left in `public/assets`, so local CI output cannot pin the
server to stale files. `bin/ci` audits the locked npm graph,
builds both asset entrypoints through Rails' `assets:precompile` hooks, and
exercises the real Firefox paste/upload specs. Node 24.22.2 is selected locally
by `.node-version`; buildpack deploys follow the `24.x` range in `package.json`.

Dokku uses the pinned Node and Ruby buildpacks in `.buildpacks`, in that order.
The Node buildpack runs `npm ci` and `npm run build`; the Ruby buildpack then
reinstalls the locked JavaScript build dependencies, builds Sass through its
Ruby gem, and precompiles all assets with Propshaft. This remains valid after the
Node buildpack prunes development dependencies. Do not set
`SKIP_YARN_INSTALL` on Dokku: unlike CI, the Ruby stage needs those install hooks
to restore the pruned build tools. `BUILDPACK_URL` must not be set for the app
because it overrides the ordered buildpack list.

Organizer URL logging and proxy rollout are covered in
[Organizer link privacy](docs/ORGANIZER_LOG_PRIVACY.md).
