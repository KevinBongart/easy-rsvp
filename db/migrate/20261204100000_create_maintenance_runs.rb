# One row per run of a nightly task (`bin/rails images:purge`), so the admin
# Maintenance page can show what each run did and alert when one fails or
# stops running. Cron output goes to Dokku's logs, which nobody reads.
class CreateMaintenanceRuns < ActiveRecord::Migration[8.1]
  def change
    create_table :maintenance_runs do |t|
      t.string :task, null: false
      t.boolean :dry_run, null: false, default: false
      t.datetime :started_at, null: false
      t.datetime :finished_at
      t.string :outcome
      t.jsonb :counts, null: false, default: {}
      t.string :error
      t.datetime :overdue_notified_at
      t.index %i[task started_at]
      t.check_constraint "outcome IN ('succeeded', 'failed', 'stopped')", name: "maintenance_runs_known_outcome"
      t.check_constraint "(outcome IS NULL) = (finished_at IS NULL)", name: "maintenance_runs_outcome_when_finished"
    end
  end
end
