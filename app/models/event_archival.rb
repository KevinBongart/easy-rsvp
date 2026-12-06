# Archives events a year after they took place (Event#archive!). Dokku runs it
# nightly (`bin/rails events:archive`, see app.json), before images:purge
# deletes the images archiving detached. Each event is archived in its own
# transaction, a run archives at most MAXIMUM_EVENTS_PER_RUN, and DRY_RUN=1
# takes the same steps and rolls each one back. The rake task records every
# run (MaintenanceRun) for the admin Maintenance page; an event that fails is
# reported to Honeybadger by id and left for the next run.
class EventArchival
  # The 2026-11-24 production copy had 4,813 events (42,953 RSVPs) due at
  # cutover, and about 280 a month become due after that (315 at the busiest).
  # 500 a night clears the backlog in ten nights and keeps up with fifty times
  # the usual pace. It also bounds a mistake the safety check below misses:
  # one night touches at most 500 events, and the Maintenance page and
  # Honeybadger show what the run did the next morning.
  MAXIMUM_EVENTS_PER_RUN = 500

  # Reported to Honeybadger instead of the exception an event raised, whose
  # message can quote SQL values or event content. It carries the event id
  # and the exception class, and the original backtrace, which holds none.
  class Failure < StandardError; end

  Result = Data.define(:dry_run, :due_events, :archived_events, :archived_rsvps, :skipped_events, :failed_events) do
    def to_s
      [ "events:archive", ("dry_run" if dry_run), *to_h.except(:dry_run).map { |name, value| "#{name}=#{value}" } ].compact.join(" ")
    end

    def success? = failed_events.zero?
  end

  def self.run(...) = new(...).run

  def initialize(now: Time.current, dry_run: false, limit: MAXIMUM_EVENTS_PER_RUN)
    @now, @dry_run, @limit = now, dry_run, limit
    @archived_events = @archived_rsvps = @skipped_events = @failed_events = 0
  end

  def run
    due_events = Event.due_for_archiving(@now)
    @due_events = due_events.count
    events = due_events.order(:id).limit(@limit).to_a
    check_selection(events)
    events.each { archive(it) }
    Result.new(dry_run: @dry_run, due_events: @due_events, archived_events: @archived_events,
      archived_rsvps: @archived_rsvps, skipped_events: @skipped_events, failed_events: @failed_events)
  end

  private

  # The query and Event#due_for_archiving? state the rule twice, in SQL and
  # in Ruby. If they disagree about any event the query picked, the query is
  # wrong, so the run stops before archiving anything: the run is recorded as
  # stopped, the admin pages show a red alert, and Honeybadger is notified.
  def check_selection(events)
    wrong = events.reject { it.due_for_archiving?(@now) }
    return if wrong.empty?

    raise MaintenanceRun::SafetyStop, "#{wrong.size} of the #{events.size} events picked are not due " \
      "(first id #{wrong.first.id}); nothing was archived"
  end

  def archive(event)
    # requires_new: a dry run inside an outer transaction still rolls back.
    Event.transaction(requires_new: true) do
      rsvps = event.rsvps.count
      if event.archive!(now: @now)
        @archived_events += 1
        @archived_rsvps += rsvps
      else
        @skipped_events += 1
      end
      raise ActiveRecord::Rollback if @dry_run
    end
  rescue StandardError => e
    @failed_events += 1
    failure = Failure.new("event #{event.id} could not be archived: #{e.class.name}")
    failure.set_backtrace(e.backtrace)
    Rails.error.report(failure, handled: true, context: { event_id: event.id })
  end
end
