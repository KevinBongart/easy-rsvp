# One run of a nightly task (see NightlyTask), recorded by
# MaintenanceRun.record for the admin Maintenance page and its alerts. Counts
# and errors never hold event content. A run killed mid-way (a deploy, an
# out-of-memory kill) keeps no outcome and shows as unfinished.
class MaintenanceRun < ApplicationRecord
  RETENTION = 1.year
  ERROR_SUMMARY_LENGTH = 200

  # Raised by a task whose own safety check refused to go on. Its message is
  # written by the task, so it is stored and shown.
  class SafetyStop < StandardError; end
  # Reported to Honeybadger for a run that did not succeed without raising.
  class Failure < StandardError; end
  # Reported to Honeybadger by NightlyTask#notify_if_overdue.
  class Overdue < StandardError; end

  enum :outcome, { succeeded: "succeeded", failed: "failed", stopped: "stopped" }

  scope :real, -> { where(dry_run: false) }
  scope :latest_per_task, -> { select("DISTINCT ON (task) maintenance_runs.*").order(:task, started_at: :desc) }

  # Records the block's run of `task` and returns its result, which answers
  # success? and to_h (the counts, stored as they are). An exception is
  # recorded and raised again, so the task still exits non-zero: a
  # SafetyStop as stopped, anything else as failed. Rows older than RETENTION
  # are pruned first.
  def self.record(task, dry_run:)
    where(started_at: ...RETENTION.ago).delete_all
    run = create!(task:, dry_run:, started_at: Time.current)
    begin
      result = yield
    rescue StandardError => e
      run.finish(e.is_a?(SafetyStop) ? :stopped : :failed, error: error_summary(e), exception: e)
      raise
    end
    run.finish(result.success? ? :succeeded : :failed, counts: result.to_h.except(:dry_run))
    result
  end

  # Only messages our tasks wrote are kept: other exceptions' messages can
  # quote SQL values or stored content.
  def self.error_summary(error)
    summary = error.is_a?(SafetyStop) ? "#{error.class.name}: #{error.message}" : error.class.name
    summary.truncate(ERROR_SUMMARY_LENGTH)
  end
  private_class_method :error_summary

  # Set to a Honeybadger check-in id to report each successful real run.
  def self.check_in_variable(task) = "HONEYBADGER_CHECKIN_#{task.upcase.tr(':', '_')}"

  # Honeybadger hears once per incident: from the first run that failed or
  # stopped after one that did not. (An exception raised again on later
  # nights still reaches Honeybadger's rake integration, which files it under
  # the same error rather than emailing again.) Dry runs are started by hand,
  # and whoever started one reads its output.
  def finish(outcome, counts: {}, error: nil, exception: nil)
    update!(outcome:, counts:, error:, finished_at: Time.current)
    return if dry_run?

    if succeeded?
      check_in
    elsif !follows_alerted_run?
      Rails.error.report(exception || Failure.new("#{task} #{outcome}; see the admin Maintenance page"),
        handled: true, context: { task:, maintenance_run_id: id })
    end
    NightlyTask.notify_overdue
  end

  def finished? = finished_at.present?

  def duration = (finished_at - started_at if finished?)

  private

  def follows_alerted_run?
    previous = self.class.real.where(task:, started_at: ...started_at).order(started_at: :desc).first
    previous.present? && (previous.failed? || previous.stopped?)
  end

  # Optional Honeybadger check-in (HONEYBADGER_CHECKIN_IMAGES_PURGE for
  # images:purge): Honeybadger emails when a successful run does not report
  # in on schedule, even while the whole app is down.
  def check_in
    check_in_id = ENV[self.class.check_in_variable(task)]
    Honeybadger.check_in(check_in_id) if check_in_id.present?
  end
end
