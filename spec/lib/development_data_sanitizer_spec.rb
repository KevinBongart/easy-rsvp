require 'rails_helper'

# Every record here is synthetic.
RSpec.describe DevelopmentDataSanitizer do
  subject(:sanitizer) { described_class.new }

  let(:connection) { ActiveRecord::Base.connection }

  def sanitize
    allow(sanitizer).to receive(:validate_target!)
    sanitizer.sanitize!
  end

  def rows(table) = connection.select_all("SELECT * FROM #{table} ORDER BY id").to_a

  def schema_columns(table) = connection.columns(table).map(&:name)

  describe 'the target' do
    it 'is refused in the test and production environments' do
      expect { sanitizer.sanitize! }.to raise_error(described_class::Error, /outside the development/)

      allow(Rails).to receive(:env).and_return('production'.inquiry)
      expect { sanitizer.sanitize! }.to raise_error(described_class::Error, /outside the development/)
    end

    it 'is refused when the connected database is not events_development' do
      allow(Rails).to receive(:env).and_return('development'.inquiry)

      expect { sanitizer.sanitize! }.to raise_error(described_class::Error, /except the local events_development/)
    end

    it 'is refused when the shell could redirect the connection' do
      allow(Rails).to receive(:env).and_return('development'.inquiry)
      stub_const('ENV', ENV.to_h.merge('PGHOST' => 'db.example.test'))

      expect { sanitizer.sanitize! }.to raise_error(described_class::Error, /Unset PGHOST/)
    end
  end

  describe 'the classification' do
    it 'covers exactly the tables and columns of the schema' do
      expected = (connection.tables - described_class::RAILS_TABLES).to_h { |table| [ table, schema_columns(table).sort ] }
      classified = DevelopmentDataClassification.tables.to_h do |table, plan|
        next [ table, expected[table] ] if plan == DevelopmentDataClassification::DELETE_ROWS

        [ table, (plan.fetch(:keep) + plan.fetch(:replace, {}).keys + plan.fetch(:clear, [])).sort ]
      end

      expect(classified).to eq(expected)
    end

    it 'refuses a column it does not cover and changes nothing' do
      create(:rsvp, name: 'Jane Doe')
      connection.execute('ALTER TABLE rsvps ADD COLUMN phone text')

      expect { sanitize }.to raise_error(described_class::Error, /rsvps\.phone/)
      expect(rows('rsvps')).to contain_exactly(a_hash_including('name' => 'Jane Doe'))
    end

    it 'refuses tables it does not cover, in any schema' do
      connection.execute('CREATE TABLE entries (id bigint); CREATE SCHEMA other; CREATE TABLE other.people (id bigint)')

      expect { sanitize }.to raise_error(described_class::Error, /entries, other\.people/)
    end

    it 'accepts a copy that predates a column of this checkout' do
      connection.execute('ALTER TABLE events DROP COLUMN legacy_hashid')

      expect { sanitize }.not_to raise_error
    end
  end

  describe 'an event' do
    let!(:event) do
      create(:event, title: 'Jane turns 40 at 12 Example Street', body: '<div>Call Jane on 555-0100</div>').tap do |event|
        event.update_columns(legacy_hashid: 'abc123')
      end
    end
    let!(:rsvp) { create(:rsvp, event:, name: 'Jane Doe', response: 'maybe') }

    it 'loses its title, description and guest names but keeps its dates and responses' do
      sanitize

      expect(event.reload.title).to match(/\A[A-Z][a-z ]+ #{event.id}\z/)
      expect(event.body.to_plain_text).to start_with('lorem ipsum')
      expect(rsvp.reload.name).to match(/\A[A-Z][a-z]+ [A-Z][a-z]+\z/)
      expect(rsvp.name).not_to include('Jane')
      expect(rsvp.response).to eq('maybe')
      expect(event.date).to eq(Date.current + 7.days)
      expect(event).to be_valid
    end

    it 'no longer answers to any of its production links' do
      token = event.admin_token
      link_id = event.link_id

      sanitize

      sanitized = Event.find(event.id)
      expect(sanitized.admin_token).to match(/\A\h{8}(-\h{4}){3}-\h{12}\z/)
      expect(sanitized.admin_token).not_to eq(token)
      expect(sanitized.legacy_hashid).to be_nil
      expect { Event.find_by_link_id!(link_id) }.to raise_error(ActiveRecord::RecordNotFound)
      expect(Event.find_by_link_id!(sanitized.link_id)).to eq(sanitized)
    end

    it 'stays covered when it is spam, unpublished or archived' do
      hidden = [ create(:event, :spam), create(:event, :unpublished), create(:event) ]
      hidden.last.update_columns(archived_at: Time.current)
      Event.update_all(title: 'Jane turns 40')

      sanitize

      expect(Event.pluck(:title).grep(/Jane/)).to be_empty
      expect(Event.distinct.count(:public_number)).to eq(4)
    end
  end

  it 'caps the length of replaced descriptions and leaves an empty one empty' do
    long, empty = create_pair(:event)
    ActionText::RichText.where(record: long).update_all(body: 'x' * 1.megabyte)
    ActionText::RichText.where(record: empty).update_all(body: '')

    sanitize

    expect(ActionText::RichText.find_by(record: long).body.to_html.length).to be_between(1_900, 2_000)
    expect(ActionText::RichText.where(record: empty).pick(Arel.sql('length(body)'))).to eq(0)
  end

  it 'deletes uploads and client digests' do
    blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new('photo'), filename: 'jane.png', content_type: 'image/png')
    ActiveStorage::Attachment.insert!({ name: 'image', record_type: 'ImageUpload', record_id: 1, blob_id: blob.id })
    ActiveStorage::VariantRecord.insert!({ blob_id: blob.id, variation_digest: 'digest' })
    connection.execute('INSERT INTO image_uploads (created_at, updated_at) VALUES (now(), now())')
    RecentEventCreation.create!(client_digest: 'digest')

    sanitize

    %w[active_storage_attachments active_storage_variant_records active_storage_blobs image_uploads recent_event_creations]
      .each { |table| expect(rows(table)).to be_empty, table }
  end

  # Asks the classification what it claims to rewrite, so a column added to it
  # later is covered without another example.
  it 'leaves nothing in any column it claims to rewrite, and writes the same values again' do
    event = create(:rsvp).event
    connection.execute("INSERT INTO legacy_event_body_conflicts (event_id, body, action_text_updated_at, event_updated_at, created_at) VALUES (#{event.id}, 'x', now(), now(), now())")
    connection.execute("INSERT INTO spam_review_statuses (id, last_error) VALUES (1, 'x')")
    plans = DevelopmentDataClassification.tables.reject { |_, plan| plan == DevelopmentDataClassification::DELETE_ROWS }
    rewritten = plans.transform_values { |plan| plan.fetch(:replace, {}).keys + plan.fetch(:clear, []) }.reject { |_, names| names.empty? }
    rewritten.each do |table, names|
      values = names.map { |name| "#{name} = #{name == 'public_number' ? '7' : "'PRODUCTION VALUE'"}" }
      connection.execute("UPDATE #{table} SET #{values.join(', ')}")
      expect(rows(table)).not_to be_empty, "no #{table} row to rewrite"
    end

    sanitize
    first = rewritten.keys.index_with { |table| rows(table) }
    sanitize

    values = rewritten.flat_map { |table, names| first[table].flat_map { |row| row.values_at(*names) } }
    expect(values).not_to include('PRODUCTION VALUE', 7)
    expect(rewritten.keys.index_with { |table| rows(table) }).to eq(first)
  end

  it 'rolls every table back when one fails' do
    rsvp = create(:rsvp, name: 'Jane Doe')
    title = rsvp.event.title
    plans = DevelopmentDataClassification.tables.merge('rsvps' => { keep: schema_columns('rsvps') - [ 'name' ], replace: { 'name' => "''" } })
    allow(DevelopmentDataClassification).to receive(:tables).and_return(plans)

    expect { sanitize }.to raise_error(ActiveRecord::StatementInvalid)
    expect(rsvp.reload.name).to eq('Jane Doe')
    expect(rsvp.event.reload.title).to eq(title)
  end
end
