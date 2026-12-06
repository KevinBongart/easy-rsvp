# A task Dokku runs every night (the cron entries in app.json), as its
# recorded runs (MaintenanceRun) show it. Every admin page shows a red alert
# while one failed or stopped on its last run, or is overdue. Dry runs are
# listed on the Maintenance page but never count here.
class NightlyTask
  DESCRIPTIONS = {
    "events:archive" => "Archives events a year after they took place, at most " \
      "#{EventArchival::MAXIMUM_EVENTS_PER_RUN} a night (EventArchival).",
    "images:purge" => "Deletes images of expired spam and images no event uses, " \
      "at most #{ImageCleanup::MAXIMUM_BLOBS_PER_RUN} a night (ImageCleanup)."
  }.freeze
  NAMES = DESCRIPTIONS.keys.freeze
  # Two missed nights, plus time for a slow run.
  OVERDUE_AFTER = 50.hours

  attr_reader :name, :last_run, :last_success

  # Two queries, whatever the number of tasks or runs.
  def self.all
    runs = MaintenanceRun.real.where(task: NAMES)
    last_runs = runs.latest_per_task.index_by(&:task)
    last_successes = runs.succeeded.latest_per_task.index_by(&:task)
    NAMES.map { new(it, last_run: last_runs[it], last_success: last_successes[it]) }
  end

  # Called after every recorded run, so one task's run also notices another
  # task whose cron stopped, and by the admin pages.
  def self.notify_overdue
    all.each(&:notify_if_overdue)
  end

  def initialize(name, last_run:, last_success:)
    @name, @last_run, @last_success = name, last_run, last_success
  end

  def description = DESCRIPTIONS.fetch(name)

  def check_in_configured? = ENV[MaintenanceRun.check_in_variable(name)].present?

  # The run whose counts say what was still due: the last one, or the last
  # success when the last run raised before counting.
  def last_counted_run
    [ last_run, last_success ].compact.find { it.counts.present? }
  end

  def alert? = failing? || overdue?

  def failing? = last_run.present? && (last_run.failed? || last_run.stopped?)

  # No success for OVERDUE_AFTER, counted from the last run when it never
  # succeeded. A task with no runs at all is never overdue: there is nothing
  # to count from, so the page says so instead. A run killed mid-way (a
  # deploy, an out-of-memory kill) is not a failure: the next night usually
  # succeeds, and repeated kills make the task overdue.
  def overdue?
    overdue_since.present? && overdue_since.started_at < OVERDUE_AFTER.ago
  end

  # The last run started but never finished, as opposed to not running at all.
  def last_run_unfinished? = last_run.present? && !last_run.finished?

  # One notice per overdue stretch, kept on the run the stretch counts from,
  # which only a new success replaces. A failing task was reported when it
  # failed.
  def notify_if_overdue
    return unless overdue? && !failing?
    return unless MaintenanceRun.where(id: overdue_since.id, overdue_notified_at: nil).update_all(overdue_notified_at: Time.current) == 1

    since = last_success ? "since #{last_success.started_at.utc.to_fs(:utc_minutes)}" : "yet"
    Rails.error.report(MaintenanceRun::Overdue.new("#{name} has not succeeded #{since}; see the admin Maintenance page"),
      handled: true, context: { task: name })
  end

  private

  def overdue_since = last_success || last_run
end
