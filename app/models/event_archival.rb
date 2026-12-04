# Archives events a year after they took place (Event#archive!). Dokku runs it
# nightly (`bin/rails events:archive`, see app.json), before images:purge
# deletes the images archiving detached. Each event is archived in its own
# transaction, a run archives at most MAXIMUM_EVENTS_PER_RUN, and DRY_RUN=1
# takes the same steps and rolls each one back. It prints a one-line summary
# of counts and never event content; an event that fails is reported to
# Honeybadger by id and left for the next run.
class EventArchival
  # The 2026-11-24 production copy had 4,813 events (42,953 RSVPs) due at
  # cutover, and about 280 a month become due after that (315 at the busiest).
  # 500 a night clears the backlog in ten nights and keeps up with fifty times
  # the usual pace, while a wrong query could reach at most 500 events before
  # someone reads the summary.
  MAXIMUM_EVENTS_PER_RUN = 500

  Result = Data.define(:dry_run, :due_events, :archived_events, :archived_rsvps, :failed_events) do
    def to_s
      [ "events:archive", ("dry_run" if dry_run), "due_events=#{due_events}", "archived_events=#{archived_events}",
        "archived_rsvps=#{archived_rsvps}", "failed_events=#{failed_events}" ].compact.join(" ")
    end

    def success? = failed_events.zero?
  end

  def self.run(...) = new(...).run

  def initialize(now: Time.current, dry_run: false, limit: MAXIMUM_EVENTS_PER_RUN)
    @now, @dry_run, @limit = now, dry_run, limit
    @archived_events = @archived_rsvps = @failed_events = 0
  end

  def run
    due_events = Event.due_for_archiving(@now)
    @due_events = due_events.count
    due_events.limit(@limit).find_each { archive(it) }
    Result.new(dry_run: @dry_run, due_events: @due_events, archived_events: @archived_events,
      archived_rsvps: @archived_rsvps, failed_events: @failed_events)
  end

  private

  def archive(event)
    # requires_new: a dry run inside an outer transaction still rolls back.
    Event.transaction(requires_new: true) do
      rsvps = event.rsvps.count
      if event.archive!(now: @now)
        @archived_events += 1
        @archived_rsvps += rsvps
      end
      raise ActiveRecord::Rollback if @dry_run
    end
  rescue StandardError => e
    @failed_events += 1
    Rails.error.report(e, handled: true, context: { event_id: event.id })
  end
end
