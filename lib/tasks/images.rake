namespace :images do
  desc "Delete images of expired spam and images no event uses (DRY_RUN=1 lists them without deleting)"
  task purge: :environment do
    # Dokku collects cron output from stdout: one line per deleted blob (id,
    # key, bytes, reason) and a summary, never event content. The admin
    # Maintenance page shows the recorded run.
    logger = ActiveSupport::Logger.new($stdout)
    dry_run = ActiveModel::Type::Boolean.new.cast(ENV["DRY_RUN"]) || false
    result = MaintenanceRun.record("images:purge", dry_run:) { ImageCleanup.run(dry_run:, logger:) }
    puts result
    # Failed storage deletes mark the run failed, which the admin pages and
    # Honeybadger report; the task still exits non-zero for Dokku.
    exit 1 unless result.success?
  end
end
