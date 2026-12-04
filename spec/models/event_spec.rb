require 'rails_helper'

RSpec.describe Event, type: :model do
  it 'builds a valid event without seed data' do
    expect(build(:event)).to be_valid
  end

  [ :title, :date, :published ].each do |attribute|
    it "requires #{attribute}" do
      event = build(:event, attribute => nil)
      expect(event).not_to be_valid
      expect(event.errors[attribute]).to be_present
    end
  end

  it 'allows an empty description' do
    expect(build(:event, body: nil)).to be_valid
  end

  it 'allows an event to remain date-only' do
    event = build(:event)

    expect(event).to be_valid
    expect(event).not_to be_timed
  end

  it 'stores a complete timed schedule in the selected time zone' do
    event = build(
      :event,
      date: Date.new(2026, 10, 10),
      start_time: '18:00',
      end_time: '21:30',
      time_zone: 'Europe/Paris'
    )

    expect(event).to be_valid
    expect(event.starts_at).to eq(Time.utc(2026, 10, 10, 16, 0))
    expect(event.ends_at).to eq(Time.utc(2026, 10, 10, 19, 30))
  end

  it 'requires both a start and end time for a timed event' do
    event = build(:event, start_time: '18:00', end_time: '', time_zone: 'Europe/Paris')

    expect(event).not_to be_valid
    expect(event.errors.added?(:end_time, :blank)).to be(true)
  end

  it 'treats blank start and end fields as a date-only event' do
    event = build(:event, start_time: '', end_time: '', time_zone: 'Europe/Paris')

    expect(event).to be_valid
    expect(event).to have_attributes(starts_at: nil, ends_at: nil, time_zone: nil)
  end

  it 'accepts a bare hour as that hour in the evening' do
    event = build(
      :event,
      date: Date.new(2026, 10, 10),
      start_time: '7',
      end_time: '10',
      time_zone: 'Europe/Paris'
    )

    expect(event).to be_valid
    expect(event.starts_at).to eq(Time.utc(2026, 10, 10, 17, 0))
    expect(event.ends_at).to eq(Time.utc(2026, 10, 10, 20, 0))
  end

  it 'accepts explicit morning times' do
    event = build(
      :event,
      date: Date.new(2026, 10, 10),
      start_time: '7 am',
      end_time: '10:30 AM',
      time_zone: 'Europe/Paris'
    )

    expect(event).to be_valid
    expect(event.starts_at).to eq(Time.utc(2026, 10, 10, 5, 0))
    expect(event.ends_at).to eq(Time.utc(2026, 10, 10, 8, 30))
  end

  it 'keeps zero-padded input in 24-hour time' do
    event = build(
      :event,
      date: Date.new(2026, 10, 10),
      start_time: '09:00',
      end_time: '11:00 AM',
      time_zone: 'Europe/Paris'
    )

    expect(event).to be_valid
    expect(event.starts_at).to eq(Time.utc(2026, 10, 10, 7, 0))
    expect(event.ends_at).to eq(Time.utc(2026, 10, 10, 9, 0))
  end

  it 'requires the end time to be after the start time' do
    event = build(:event, start_time: '18:00', end_time: '17:00', time_zone: 'Europe/Paris')

    expect(event).not_to be_valid
    expect(event.errors[:end_time]).to include('must be after the start time')
  end

  it 'requires a recognized time zone for a timed event' do
    event = build(
      :event,
      start_time: '18:00',
      end_time: '21:00',
      time_zone: 'Central Time (US & Canada)'
    )

    expect(event).not_to be_valid
    expect(event.errors[:time_zone]).to include("isn't recognized")
  end

  it 'requires a time zone for a timed event' do
    event = build(:event, start_time: '18:00', end_time: '21:00', time_zone: '')

    expect(event).not_to be_valid
    expect(event.errors[:time_zone]).to include("can't be blank")
  end

  it 'can return a timed event to a date-only event' do
    event = create(:event, :timed)

    expect(event.update(start_time: '', end_time: '', time_zone: 'Europe/Paris')).to be(true)
    expect(event.reload).to have_attributes(starts_at: nil, ends_at: nil, time_zone: nil)
  end

  it 'ignores retained time fields when the schedule is disabled' do
    event = create(:event, :timed)

    expect(event.update(
      schedule_enabled: false,
      start_time: '6:00 PM',
      end_time: '9:00 PM',
      time_zone: 'Europe/Paris'
    )).to be(true)
    expect(event.reload).to have_attributes(starts_at: nil, ends_at: nil, time_zone: nil)
  end

  it 'rejects an incomplete schedule at the database boundary' do
    event = create(:event)

    expect do
      described_class.transaction(requires_new: true) do
        event.update_columns(starts_at: Time.current, time_zone: 'UTC')
      end
    end.to raise_error(ActiveRecord::StatementInvalid, /events_schedule_complete/)
  end

  it 'rejects a non-increasing schedule at the database boundary' do
    event = create(:event)
    timestamp = Time.utc(event.date.year, event.date.month, event.date.day, 12)

    expect do
      described_class.transaction(requires_new: true) do
        event.update_columns(starts_at: timestamp, ends_at: timestamp, time_zone: 'UTC')
      end
    end.to raise_error(ActiveRecord::StatementInvalid, /events_schedule_ordered/)
  end

  it 'rejects schedule timestamps outside the event date at the database boundary' do
    event = create(:event, date: Date.new(2026, 10, 10))

    expect do
      described_class.transaction(requires_new: true) do
        event.update_columns(
          starts_at: Time.utc(2026, 10, 11, 16),
          ends_at: Time.utc(2026, 10, 11, 17),
          time_zone: 'Europe/Paris'
        )
      end
    end.to raise_error(ActiveRecord::StatementInvalid, /events_schedule_matches_date/)
  end

  it 'rejects an unknown schedule time zone at the database boundary' do
    event = create(:event)

    expect do
      described_class.transaction(requires_new: true) do
        event.update_columns(
          starts_at: Time.current,
          ends_at: 1.hour.from_now,
          time_zone: 'Atlantis/Nowhere'
        )
      end
    end.to raise_error(ActiveRecord::StatementInvalid, /time zone .* not recognized/)
  end

  it 'stores descriptions in Action Text without a legacy events column' do
    expect(described_class.connection.column_exists?(:events, :body)).to be(false)
    expect(described_class.reflect_on_association(:rich_text_body)).to be_present
  end

  it 'publishes new events and shows guest names by default' do
    event = create(:event)
    expect(event.reload).to have_attributes(published: true, show_rsvp_names: true)
  end

  it 'rejects a missing publication state at the database boundary' do
    event = create(:event)

    expect do
      described_class.transaction(requires_new: true) { event.update_column(:published, nil) }
    end.to raise_error(ActiveRecord::NotNullViolation)
    expect(event.reload.published).to be(true)
  end

  it 'generates a different organizer credential for each saved event' do
    first, second = create_list(:event, 2)
    expect(first.admin_token).to match(/\A[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\z/)
    expect(first.admin_token).not_to eq(second.admin_token)
  end

  it 'keeps the organizer credential when editing an event' do
    event = create(:event)
    expect { event.update!(title: 'Updated party') }.not_to change { event.reload.admin_token }
  end

  it 'uses a readable slug after its short link id, which encodes a random public number' do
    event = create(:event, title: "Alice's garden party!")

    expect(Event::PUBLIC_NUMBERS).to cover(event.public_number)
    expect(event.link_id).to match(/\A[a-zA-Z0-9]{8,10}\z/)
    expect(Event::LINK_IDS.decode(event.link_id)).to eq([ event.public_number ])
    expect(event.to_param).to eq("#{event.link_id}-alice-s-garden-party")
    expect(Event.find_by_link_id!(event.link_id)).to eq(event)
  end

  it 'keeps encoding public numbers exactly as the links already shared do' do
    expect({ 0 => 'bMZn4Y5F', 1 => 'UkLWZg9D', 123_456_789 => 'rDOOFWCl', 2**47 => 'VGpfQ57ky', 2**48 - 1 => 'ARSlJ2zOio' })
      .to eq([ 0, 1, 123_456_789, 2**47, 2**48 - 1 ].index_with { |public_number| Event::LINK_IDS.encode([ public_number ]) })
  end

  it 'gives consecutive events unrelated link ids that their ids do not reveal' do
    first, second = create_list(:event, 2)

    expect(second.id).to eq(first.id + 1)
    expect((second.public_number - first.public_number).abs).to be > 1
    expect(first.link_id).not_to eq(second.link_id)
    [ first, second ].each do |event|
      expect(event.link_id).not_to include(event.hashid, event.id.to_s)
    end
  end

  it 'answers only to the canonical encoding of its public number' do
    event = create(:event)
    characters = [ *'a'..'z', *'A'..'Z', *'0'..'9' ]
    alias_id = characters.map { |character| "#{event.link_id}#{character}" }
      .find { |candidate| Event::LINK_IDS.decode(candidate) == [ event.public_number ] }

    expect(alias_id).to be_present
    expect { Event.find_by_link_id!(alias_id) }.to raise_error(ActiveRecord::RecordNotFound)
    expect { Event.find_by_link_id!(event.link_id.swapcase) }.to raise_error(ActiveRecord::RecordNotFound)
    expect { Event.find_by_link_id!(event.public_number.to_s) }.to raise_error(ActiveRecord::RecordNotFound)
  end

  it 'changes only the title portion of the public URL after renaming' do
    event = create(:event)
    old_link_id = event.link_id
    event.update!(title: 'A new title')
    expect(event.reload.to_param).to eq("#{old_link_id}-a-new-title")
  end

  it 'answers to its old hashid only when created before link ids' do
    legacy = create(:event)
    legacy.update_column(:legacy_hashid, legacy.hashid)
    current = create(:event)

    expect(current.reload.legacy_hashid).to be_nil
    expect(Event.find_by_link_id!(legacy.hashid)).to eq(legacy)
    expect { Event.find_by_link_id!(current.hashid) }.to raise_error(ActiveRecord::RecordNotFound)
    expect { Event.find_by_link_id!(current.id.to_s) }.to raise_error(ActiveRecord::RecordNotFound)
    expect { Event.where(admin_token: current.admin_token).find_by_link_id!(legacy.link_id) }.to raise_error(ActiveRecord::RecordNotFound)
  end

  context 'when the previous release creates it during the deploy' do
    def insert_as_previous_release(title)
      Event.insert({ title:, date: Date.current, admin_token: SecureRandom.uuid, created_at: Time.current, updated_at: Time.current })
      Event.find_by!(title:)
    end

    it 'gets a public number and stores its hashid the first time its hashid link is followed' do
      event = insert_as_previous_release('Created mid-deploy')

      expect(event.link_id).to match(/\A[a-zA-Z0-9]{8,10}\z/)
      expect(event.legacy_hashid).to eq(Event::PENDING_LEGACY_HASHID)
      expect(Event.find_by_link_id!(event.hashid)).to eq(event)
      expect(event.reload.legacy_hashid).to eq(event.hashid)
      expect(Event.find_by_link_id!(event.hashid)).to eq(event)
    end

    it 'does not answer to an empty link id' do
      insert_as_previous_release('Created mid-deploy')

      expect { Event.find_by_link_id!('') }.to raise_error(ActiveRecord::RecordNotFound)
    end
  end

  it 'scopes responses to their event' do
    own = create(:rsvp)
    other = create(:rsvp)
    expect(own.event.rsvps).to contain_exactly(own)
    expect(own.event.rsvps).not_to include(other)
  end

  it 'deletes an event without responses' do
    event = create(:event)
    expect { event.destroy! }.to change(described_class, :count).by(-1)
  end

  it 'deletes an event and its responses together' do
    event = create(:rsvp).event
    expect { event.destroy! }.to change(Rsvp, :count).by(-1)
    expect(described_class.exists?(event.id)).to be(false)
  end

  describe 'spam scopes' do
    it 'separates events marked as spam from the rest' do
      legitimate = create(:event)
      spam = create(:event, :spam)

      expect(Event.spam).to contain_exactly(spam)
      expect(Event.not_spam).to contain_exactly(legitimate)
    end

    it 'finds spam whose images have expired' do
      now = Time.current
      old, recent = now - 30.days - 1.minute, now - 30.days + 1.minute
      create(:event)
      operator = create(:event).tap { |event| event.update_columns(spam_at: now - 60.days, spam_source: :operator, spam_decided_at: old) }
      undecided = create(:event).tap { |event| event.update_columns(spam_at: old, spam_source: :operator, spam_decided_at: nil) }
      create(:event).update_columns(spam_at: now - 60.days, spam_source: :operator, spam_decided_at: recent)
      automatic = create(:event).tap { |event| event.update_columns(spam_at: old, spam_source: :automatic, updated_at: old) }
      create(:event).update_columns(spam_at: old, spam_source: :automatic, updated_at: recent)
      create(:event).update_columns(spam_at: recent, spam_source: :automatic, updated_at: old)
      create(:event).update_columns(spam_at: nil, spam_source: :cleared, spam_decided_at: old, updated_at: old)

      expect(Event.spam_images_expired(now)).to contain_exactly(operator, undecided, automatic)
    end
  end

  describe 'spam commands' do
    def creation_of(event, spam_at: nil)
      RecentEventCreation.create!(client_digest: 'client', event:, spam_at:)
    end

    it 'marks an event as spam for the operator, without counting as an edit' do
      event = create(:event).tap { |created| created.update_columns(updated_at: 1.day.ago) }
      creation = creation_of(event)

      event.mark_as_spam!

      expect(event.reload).to have_attributes(spam_source: 'operator', spam_at: be_present, spam_decided_at: be_present,
                                              updated_at: be_within(1.second).of(1.day.ago))
      expect(event).to be_spam_locked
      expect(creation.reload.spam_at).to be_present
    end

    it 'keeps the time of an earlier automatic flag when the operator confirms it' do
      event = create(:event, :flagged_as_spam)
      flagged_at = event.reload.spam_at

      travel(1.hour) { event.mark_as_spam! }

      expect(event.reload).to have_attributes(spam_source: 'operator', spam_at: flagged_at,
                                              spam_decided_at: be_within(1.second).of(1.hour.from_now))
    end

    it 'marks spam even when the event no longer passes validation' do
      event = create(:event)
      event.update_columns(title: '')

      event.mark_as_spam!

      expect(event.reload).to be_spam_locked
    end

    it 'marks an event as not spam and lifts its creator block' do
      event = create(:event, :spam)
      creation = creation_of(event, spam_at: Time.current)

      event.mark_as_not_spam!

      expect(event.reload).to have_attributes(spam_source: 'cleared', spam_at: nil, spam_decided_at: be_present)
      expect(event).to be_cleared_of_spam
      expect(creation.reload.spam_at).to be_nil
    end

    it 'flags an event as spam with the score that set it, without counting as an edit' do
      event = create(:event).tap { |created| created.update_columns(updated_at: 1.day.ago) }
      creation = creation_of(event)

      event.flag_as_spam!(score: 0.93)

      expect(event.reload).to have_attributes(spam_source: 'automatic', spam_at: be_present, spam_score: 0.93,
                                              spam_decided_at: nil, updated_at: be_within(1.second).of(1.day.ago))
      expect(event).to be_flagged_as_spam
      expect(creation.reload.spam_at).to be_present
    end

    it 'keeps the first spam time a creation recorded' do
      event = create(:event)
      creation = creation_of(event, spam_at: 1.hour.ago)

      event.mark_as_spam!

      expect(creation.reload.spam_at).to be_within(1.second).of(1.hour.ago)
    end
  end

  describe '#confidently_spam?' do
    def flagged(title, spam_score: nil)
      create(:event, :flagged_as_spam, title: title).tap { |event| event.update_columns(spam_score: spam_score) }
    end

    it 'needs two Ruby rule reasons' do
      expect(flagged('Robux generator')).not_to be_confidently_spam
      expect(flagged('NextGen Peptides working coupon code: NEX55 – 25% Off')).to be_confidently_spam
    end

    it 'counts a Jev score of at least 0.98' do
      expect(flagged('Garden party', spam_score: 0.98)).to be_confidently_spam
      expect(flagged('Garden party', spam_score: 0.97)).not_to be_confidently_spam
    end

    it 'counts reasons found in the description' do
      event = flagged('Garden party')
      event.update_columns(title: 'Robux generator')
      event.body.update!(body: "<div>#{'Buy now. ' * 800}</div>")

      expect(Event.find(event.id)).to be_confidently_spam
    end

    it 'stays confident through edits while the event stays flagged' do
      event = flagged('NextGen Peptides working coupon code: NEX55 – 25% Off')

      event.update!(title: 'NEX55 – 25% Off')
      expect(event).to be_flagged_as_spam
      expect(event).to be_confidently_spam

      event.update!(title: 'Garden party')
      expect(event).not_to be_spam
      event.update!(title: 'Robux generator')
      expect(event).to be_confidently_spam
    end

    it 'stays confident after an edit when Jev was confident' do
      event = flagged('Robux generator', spam_score: 0.99)

      event.update!(title: 'Robux generator online')
      expect(event).to have_attributes(spam_score: nil, spam_verdict_hidden: true)
      expect(event).to be_confidently_spam
    end

    it 'does not become confident through edits of a less certain flag' do
      event = flagged('Robux generator')

      event.update!(title: 'Robux generator 2026')
      expect(event).to be_flagged_as_spam
      expect(event).not_to be_confidently_spam
    end

    it 'only applies to automatic flags' do
      title = 'NextGen Peptides working coupon code: NEX55 – 25% Off'

      expect(create(:event, :spam, title: title, spam_score: 0.99)).not_to be_confidently_spam
      expect(create(:event, title: 'Garden party', spam_score: 0.99)).not_to be_confidently_spam
    end
  end
end
