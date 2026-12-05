namespace :events do
  desc "Archive events a year after they took place (DRY_RUN=1 counts them without archiving)"
  task archive: :environment do
    dry_run = ActiveModel::Type::Boolean.new.cast(ENV["DRY_RUN"]) || false
    result = MaintenanceRun.record("events:archive", dry_run:) { EventArchival.run(dry_run:) }
    # Dokku collects cron output from stdout: counts only, never event
    # content. The admin Maintenance page shows the recorded run.
    puts result
    # Failed events mark the run failed, which the admin pages and Honeybadger
    # report; the task still exits non-zero for Dokku.
    exit 1 unless result.success?
  end
end
