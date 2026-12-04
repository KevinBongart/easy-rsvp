namespace :events do
  desc "Archive events a year after they took place (DRY_RUN=1 counts them without archiving)"
  task archive: :environment do
    result = EventArchival.run(dry_run: ActiveModel::Type::Boolean.new.cast(ENV["DRY_RUN"]) || false)
    # Dokku collects cron output from stdout: counts only, never event content.
    puts result
    # A non-zero exit makes failed events visible in Dokku's cron logs; each
    # one was also reported to Honeybadger.
    exit 1 unless result.success?
  end
end
