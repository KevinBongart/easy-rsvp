require 'rails_helper'

RSpec.describe EventArchival do
  include ActiveJob::TestHelper

  let(:now) { Time.current }

  def past_event(took_place: 13.months.ago, created: took_place - 1.month, **attributes)
    create(:event, title: 'Birthday at 12 Example Street', body: '<div>Call Jane on 555-0100</div>',
      date: took_place.to_date, created_at: created, **attributes)
  end

  def upload(bytes = 'image bytes')
    travel_to(3.days.ago) do
      ActiveStorage::Blob.create_and_upload!(io: StringIO.new(bytes), filename: 'photo.png', content_type: 'image/png')
    end
  end

  def embed(blob) = %(<action-text-attachment sgid="#{blob.attachable_sgid}"></action-text-attachment>)

  describe 'Event.due_for_archiving' do
    it 'selects events that took place, and were created, more than a year ago' do
      due = past_event(took_place: 366.days.ago)
      past_event(took_place: 364.days.ago)
      upcoming_mistyped_year = past_event(took_place: Date.new(1, 12, 31), created: 1.week.ago)
      already_archived = past_event.tap(&:archive!)

      expect(Event.due_for_archiving(now)).to contain_exactly(due)
      expect(Event.due_for_archiving(now + 1.year)).to include(upcoming_mistyped_year)
      expect(Event.due_for_archiving(now + 1.year)).not_to include(already_archived)
    end

    it 'selects events created more than five years ago whatever their date, as Event#due_for_archiving? does' do
      far_future = past_event(took_place: Date.new(2206, 1, 1), created: 5.years.ago - 1.day)
      recent_far_future = past_event(took_place: Date.new(2206, 1, 1), created: 5.years.ago + 1.day)

      expect(Event.due_for_archiving(now)).to contain_exactly(far_future)
      expect(far_future).to be_due_for_archiving(now)
      expect(recent_far_future).not_to be_due_for_archiving(now)
      expect(described_class.run(now:)).to have_attributes(due_events: 1, archived_events: 1)
      expect(far_future.reload).to be_archived
    end

    it 'includes spam' do
      spam = past_event(spam_at: 13.months.ago, spam_source: 'operator')

      expect(Event.due_for_archiving(now)).to contain_exactly(spam)
    end
  end

  describe 'Event#archive!' do
    it 'replaces the title, description and guest names with fixed, non-empty text, keeping every response' do
      event = past_event(show_rsvp_names: false)
      %w[yes yes maybe no].each { |response| create(:rsvp, event:, name: 'Jane Doe', response:) }

      expect(event.archive!(now:)).to be(true)

      event = Event.find(event.id)
      expect(event).to have_attributes(title: 'Archived event', archived_at: be_within(1.second).of(now), show_rsvp_names: false)
      expect(event.to_param).to end_with('-archived-event')
      expect(event.body.to_plain_text).to eq('This event has been archived. Its details and guest names have been removed.')
      expect(event.rsvps.pluck(:name).uniq).to eq([ 'Archived RSVP' ])
      expect(event.rsvps.group(:response).count).to eq('yes' => 2, 'maybe' => 1, 'no' => 1)
    end

    it 'gives an event without a description the archived one' do
      event = past_event(body: nil)

      event.archive!(now:)

      expect(event.reload.body.to_plain_text).to start_with('This event has been archived.')
    end

    it 'deletes the legacy description kept for review' do
      event = past_event
      LegacyEventBodyConflict.create!(event:, body: '<div>Old text</div>', event_updated_at: now, action_text_updated_at: now)

      event.archive!(now:)

      expect(LegacyEventBodyConflict.where(event:)).not_to exist
    end

    it 'keeps the date, schedule, publication, spam state and updated_at, and runs no spam check or review' do
      event = past_event(published: false).tap { it.update_columns(spam_at: 13.months.ago, spam_source: 'automatic', spam_score: 0.95) }
      before = event.reload.attributes.except('title', 'archived_at')
      allow(Event::SpamReview).to receive(:enabled?).and_return(true)
      allow(Event::SpamCheck).to receive(:spam?).and_call_original

      expect { event.archive!(now:) }.not_to have_enqueued_job
      expect(event.reload.attributes.except('title', 'archived_at')).to eq(before)
      expect(Event::SpamCheck).not_to have_received(:spam?)
      expect(RecentEventCreation.where.not(spam_at: nil)).not_to exist
    end

    it 'does nothing to an event already archived' do
      event = past_event
      event.archive!(now: 1.day.ago)

      expect(event.archive!(now:)).to be(false)
      expect(event.reload.archived_at).to be_within(1.second).of(1.day.ago)
    end

    it 'does nothing to an event that is not due' do
      event = create(:event, date: 13.months.ago.to_date, created_at: 1.week.ago)

      expect(event.archive!(now:)).to be(false)
      expect(event.reload).not_to be_archived
    end

    it 'detaches embedded images, which images:purge then deletes unless another event still uses them' do
      own, shared, linked_legacy = upload('a'), upload('b'), upload('c')
      legacy_upload = ImageUpload.new.tap { it.image.attach(linked_legacy) }.tap(&:save!)
      legacy_url = "/rails/active_storage/blobs/redirect/#{linked_legacy.signed_id}/photo.png"
      event = past_event
      event.update!(body: "#{embed(own)}#{embed(shared)}<img src=\"#{legacy_url}\">")
      create(:event, body: embed(shared))

      event.archive!(now:)
      ImageCleanup.run(logger: ActiveSupport::Logger.new(nil))

      expect(ActiveStorage::Blob.where(id: [ own.id, linked_legacy.id ])).to be_empty
      expect(ImageUpload.where(id: legacy_upload.id)).not_to exist
      expect(ActiveStorage::Blob.exists?(shared.id)).to be(true)
      expect(event.reload.body.body.attachables).to be_empty
    end
  end

  it 'archives due events, counting events and RSVPs' do
    due = past_event
    create_list(:rsvp, 3, event: due)
    upcoming = create(:event, title: 'Next week')

    result = described_class.run(now:)

    expect(result).to have_attributes(dry_run: false, due_events: 1, archived_events: 1, archived_rsvps: 3, failed_events: 0)
    expect(result).to be_success
    expect(result.to_s).to eq('events:archive due_events=1 archived_events=1 archived_rsvps=3 skipped_events=0 failed_events=0')
    expect(due.reload).to be_archived
    expect(upcoming.reload).not_to be_archived
  end

  it 'stops before archiving anything when the query picks an event the rule says is not due' do
    due = past_event
    upcoming = create(:event, title: 'Next week')
    allow(Event).to receive(:due_for_archiving).and_return(Event.where(id: [ due.id, upcoming.id ]))

    expect { described_class.run(now:) }.to raise_error(MaintenanceRun::SafetyStop,
      "1 of the 2 events picked are not due (first id #{upcoming.id}); nothing was archived")
    expect(due.reload).not_to be_archived
    expect(upcoming.reload).not_to be_archived
  end

  it 'skips an event whose organizer moved its date after the run picked it' do
    event = past_event
    allow_any_instance_of(Event).to receive(:archive!).and_wrap_original do |archive, **options|
      Event.where(id: archive.receiver.id).update_all(date: 1.month.from_now.to_date)
      archive.call(**options)
    end

    expect(described_class.run(now:)).to have_attributes(due_events: 1, archived_events: 0, skipped_events: 1, failed_events: 0)
    expect(event.reload).not_to be_archived
    expect(event.title).to eq('Birthday at 12 Example Street')
  end

  it 'is idempotent' do
    past_event

    described_class.run(now:)

    expect(described_class.run(now:)).to have_attributes(due_events: 0, archived_events: 0)
  end

  it 'archives at most MAXIMUM_EVENTS_PER_RUN a run, leaving the rest for the next' do
    stub_const('EventArchival::MAXIMUM_EVENTS_PER_RUN', 2)
    3.times { past_event }

    expect(described_class.run(now:)).to have_attributes(due_events: 3, archived_events: 2)
    expect(described_class.run(now:)).to have_attributes(due_events: 1, archived_events: 1)
  end

  it 'previews a run without changing anything' do
    event = past_event
    create(:rsvp, event:, name: 'Jane Doe')

    result = described_class.run(now:, dry_run: true)

    expect(result).to have_attributes(dry_run: true, due_events: 1, archived_events: 1, archived_rsvps: 1)
    expect(result.to_s).to start_with('events:archive dry_run due_events=1 ')
    expect(event.reload).to have_attributes(title: 'Birthday at 12 Example Street', archived_at: nil)
    expect(event.body.to_plain_text).to include('Jane')
    expect(event.rsvps.pluck(:name)).to eq([ 'Jane Doe' ])
  end

  it 'reports an event that fails to Honeybadger by id and exception class only, and archives the others' do
    failing, fine = past_event, past_event
    allow_any_instance_of(Event).to receive(:archive!).and_wrap_original do |original, **options|
      raise ActiveRecord::StatementInvalid, "PG::Error: value 'Jane Doe' is invalid" if original.receiver.id == failing.id

      original.call(**options)
    end
    allow(Rails.error).to receive(:report)

    result = described_class.run(now:)

    expect(result).to have_attributes(archived_events: 1, failed_events: 1)
    expect(result).not_to be_success
    expect(Rails.error).to have_received(:report).once.with(
      an_instance_of(EventArchival::Failure).and(have_attributes(
        message: "event #{failing.id} could not be archived: ActiveRecord::StatementInvalid", cause: nil, backtrace: be_present
      )),
      handled: true, context: { event_id: failing.id }
    )
    expect(fine.reload).to be_archived
    expect(failing.reload).not_to be_archived
  end

  it 'leaves the admin statistics unchanged' do
    travel_to(Time.zone.local(2026, 12, 4, 12)) do
      events = Array.new(3) { |index| past_event(created: (14 + index).months.ago) }
      spam = past_event(created: 13.months.ago, spam_at: 13.months.ago, spam_source: 'operator')
      create(:rsvp, event: events.first, response: 'maybe')
      create(:rsvp, event: spam, response: 'no')
      statistics = lambda do
        event_stats, spam_stats = Admin::EventStats.new(Event.not_spam), Admin::EventStats.new(Event.spam)
        [ event_stats.total_events, event_stats.oldest_creation_date, event_stats.yearly_chart, event_stats.monthly_chart,
          spam_stats.monthly_chart, Rsvp.group(:response).count, Event.joins(:rsvps).group(:id).count ]
      end
      before = statistics.call

      expect(described_class.run).to have_attributes(archived_events: 4)
      expect(statistics.call).to eq(before)
    end
  end
end
