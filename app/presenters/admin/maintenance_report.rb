module Admin
  # The numbers on the admin Maintenance page. Aggregates only: nothing here
  # reads event text, guest names, tokens, or client digests' values. About
  # fifteen small queries whatever the size of the database; the image
  # backlog comes from the last run, since finding it means reading every
  # description (about 12 seconds on the 2026-11 production copy).
  class MaintenanceReport
    RECENT_RUNS = 30.days
    # Production ran 15.1 in 2026-12; docs/POSTGRESQL_UPGRADE.md moves it to 18.
    RECOMMENDED_POSTGRESQL_MAJOR = 18
    # https://www.postgresql.org/support/versioning/
    POSTGRESQL_END_OF_LIFE = {
      13 => Date.new(2025, 11, 13),
      14 => Date.new(2026, 11, 12),
      15 => Date.new(2027, 11, 11),
      16 => Date.new(2028, 11, 9),
      17 => Date.new(2029, 11, 8),
      18 => Date.new(2030, 11, 14)
    }.freeze
    LARGEST_TABLES = 5

    attr_reader :nightly_tasks

    def initialize(nightly_tasks, now: Time.current)
      @nightly_tasks, @now = nightly_tasks, now
    end

    # Real and dry runs from the last RECENT_RUNS, newest first, by task.
    def recent_runs
      @recent_runs ||= MaintenanceRun.where(started_at: (@now - RECENT_RUNS)..).order(started_at: :desc).group_by(&:task)
    end

    # The newest images:purge run whose counts say what is due: a real run
    # counts what it left, a dry run everything due, since it deletes nothing.
    def counted_image_purge
      real = nightly_tasks.find { it.name == "images:purge" }&.last_counted_run
      dry = recent_runs.fetch("images:purge", []).find { it.dry_run? && it.counts.present? }
      [ real, dry ].compact.max_by(&:started_at)
    end

    # Shown while a task has no real run yet, so a dry run run by hand is not
    # mistaken for nothing having happened.
    def latest_dry_run(task) = recent_runs.fetch(task, []).find(&:dry_run?)

    # Counted live: an indexed query, unlike the images due.
    def events_due_for_archiving = Event.due_for_archiving(@now).count

    def archived_event_count = Event.where.not(archived_at: nil).count

    # Every stored file, resized copies included, unlike the counts of images
    # due (ImageCleanup#due).
    def stored_file_count = ActiveStorage::Blob.count

    def stored_file_bytes = ActiveStorage::Blob.sum(:byte_size)

    # Columns of the "Events created" table, shortest first.
    SPAM_WINDOWS = { "Last 24 hours" => 1.day, "Last 7 days" => 7.days, "Last 30 days" => 30.days,
                     "Last 12 months" => 12.months }.freeze

    # Events created in each of SPAM_WINDOWS, by spam_source: nil (legitimate
    # or not yet reviewed), "cleared", "automatic", "operator". One query:
    # { "Last 24 hours" => { nil => 3, "automatic" => 1 }, ... }
    def events_created_by_spam_source
      counts = SPAM_WINDOWS.values.map do |window|
        Arel.sql(Event.sanitize_sql_array([ "COUNT(*) FILTER (WHERE events.created_at >= ?)", @now - window ]))
      end
      rows = Event.where(created_at: (@now - SPAM_WINDOWS.values.max)..).group(:spam_source).pluck(:spam_source, *counts)
      SPAM_WINDOWS.keys.each_with_index.to_h { |label, index| [ label, rows.to_h { [ it.first, it[index + 1] ] } ] }
    end

    def jev_scored_count(window) = recent_events(window).where.not(spam_score: nil).count

    def jev_flagged_count(window)
      recent_events(window).spam_source_automatic.where(spam_score: Event::SpamReview::THRESHOLD..).count
    end

    def unreviewed_count(window) = recent_events(window).without_spam_review.count

    def limited_client_count = RecentEventCreation.limited_client_count

    def legacy_body_conflict_count = LegacyEventBodyConflict.count

    def postgresql_version
      version = connection.database_version
      "#{version / 10_000}.#{version % 10_000}"
    end

    def postgresql_major = connection.database_version / 10_000

    def postgresql_end_of_life = POSTGRESQL_END_OF_LIFE[postgresql_major]

    def postgresql_upgrade_recommended? = postgresql_major < RECOMMENDED_POSTGRESQL_MAJOR

    # Versions older than the table are long past their end of life.
    def postgresql_past_end_of_life?
      postgresql_major < POSTGRESQL_END_OF_LIFE.keys.min || postgresql_end_of_life&.past?
    end

    def database_bytes = connection.select_value("SELECT pg_database_size(current_database())")

    # [name, bytes including indexes and TOAST, estimated rows], largest first.
    # The estimate is nil until PostgreSQL first analyzes the table (reltuples
    # is -1), rather than a misleading 0.
    def largest_tables
      connection.select_rows(<<~SQL.squish)
        SELECT tables.relname, pg_total_relation_size(tables.relid), NULLIF(classes.reltuples, -1)::bigint
        FROM pg_stat_user_tables tables JOIN pg_class classes ON classes.oid = tables.relid
        ORDER BY pg_total_relation_size(tables.relid) DESC
        LIMIT #{LARGEST_TABLES}
      SQL
    end

    # Dokku sets GIT_REV to the deployed commit.
    def release = ENV["GIT_REV"].presence&.first(7) || "unknown"

    private

    def connection = ActiveRecord::Base.connection

    def recent_events(window) = Event.where(created_at: (@now - window)..)
  end
end
