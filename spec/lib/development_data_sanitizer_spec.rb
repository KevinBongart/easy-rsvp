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
      stub_const('ENV', ENV.to_h.except(*described_class::REDIRECTING_VARIABLES))

      expect { sanitizer.sanitize! }.to raise_error(described_class::Error, /except the local events_development/)
    end

    it 'is refused when the server is not on this machine' do
      allow(Rails).to receive(:env).and_return('development'.inquiry)
      stub_const('ENV', ENV.to_h.except(*described_class::REDIRECTING_VARIABLES))
      allow(connection).to receive(:select_rows).and_return([ [ described_class::DEVELOPMENT_DATABASE, '10.0.0.5' ] ])

      expect { sanitizer.sanitize! }.to raise_error(described_class::Error, /except the local events_development/)
    end

    it 'is refused when the shell could redirect the connection' do
      allow(Rails).to receive(:env).and_return('development'.inquiry)
      stub_const('ENV', ENV.to_h.merge('PGHOST' => 'db.example.test'))

      expect { sanitizer.sanitize! }.to raise_error(described_class::Error, /Unset PGHOST/)
    end
  end

  # Runs for real on the test database, which stands in for the import.
  describe 'the import' do
    let(:configured) { ActiveRecord::Base.connection_db_config }
    let(:connected_to) { [] }

    before do
      configured
      allow(Rails).to receive(:env).and_return('development'.inquiry)
      stub_const('ENV', ENV.to_h.except(*described_class::REDIRECTING_VARIABLES))
      stub_const("#{described_class}::LOOPBACK_ADDRESSES", [ connection.select_value('SELECT host(inet_server_addr())') ])
      allow(ActiveRecord::Base).to receive(:establish_connection) do |config|
        connected_to << (config.is_a?(Hash) ? config[:database] : config.database)
      end
      create(:event, title: 'Jane turns 40')
    end

    it 'is sanitized, marked as development and disconnected from' do
      stub_const("#{described_class}::IMPORT_DATABASE", configured.database)

      sanitizer.sanitize_import!

      expect(Event.pluck(:title).grep(/Jane|Doe/)).to be_empty
      expect(ActiveRecord::Base.connection_pool.internal_metadata[:environment]).to eq('development')
      expect(connected_to).to eq([ configured.database, configured.database ])
    end

    it 'is refused when the connection is to another database, which stays as it was' do
      stub_const("#{described_class}::DEVELOPMENT_DATABASE", configured.database)

      expect { sanitizer.sanitize_import! }.to raise_error(described_class::Error, /except the local events_development_import/)
      expect(Event.pluck(:title).grep(/Jane|Doe/)).not_to be_empty
      expect(connected_to).to eq([ 'events_development_import', configured.database ])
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

      event = Event.sole
      rsvp = event.rsvps.sole
      expect(event.title).to match(/\A[A-Z][a-z ]+ #{event.id}\z/)
      expect(event.body.to_plain_text).to start_with('lorem ipsum')
      expect(rsvp.name).to match(/\A[A-Z][a-z]+ [A-Z][a-z]+\z/)
      expect(rsvp.name).not_to include('Jane')
      expect(rsvp.response).to eq('maybe')
      expect(event.date).to eq(Date.current + 7.days)
      expect(event).to be_valid
    end

    it 'no longer answers to any of its production links' do
      token = event.admin_token
      link_id = event.link_id
      old_link = event.hashid

      sanitize

      sanitized = Event.sole
      expect(sanitized.hashid).not_to eq(old_link)
      expect(Event.decode_id(old_link)).to eq(event.id)
      expect(Event.exists?(event.id)).to be(false)
      expect(sanitized.admin_token).to match(/\A\h{8}(-\h{4}){3}-\h{12}\z/)
      expect(sanitized.admin_token).not_to eq(token)
      expect(sanitized.legacy_hashid).to be_nil
      expect { Event.find_by_link_id!(link_id) }.to raise_error(ActiveRecord::RecordNotFound)
      expect(Event.find_by_link_id!(sanitized.link_id)).to eq(sanitized)
    end

    it 'keeps its own guests and description under a new id, which a second run leaves alone' do
      other = create(:event, body: '<div>Bring a longer description than the other one</div>')
      create_pair(:rsvp, event: other)
      lengths = ->(id) { connection.select_value("SELECT length(body) FROM action_text_rich_texts WHERE record_id = #{id}") }
      before = [ event, other ].map(&:reload).map { |record| [ record.created_at, record.rsvps.ids.sort, lengths.call(record.id) ] }

      sanitize
      ids = Event.order(:created_at, :id).ids
      after = Event.all.map { |record| [ record.created_at, record.rsvps.ids.sort, lengths.call(record.id) ] }
      sanitize

      expect(after).to match_array(before)
      expect(ids).to all(be > described_class::FIRST_LOCAL_EVENT_ID)
      expect(Event.order(:created_at, :id).ids).to eq(ids)
      expect(create(:event).id).to be > ids.max
    end

    it 'leaves the keys between tables as strict as before' do
      deferrable = -> { connection.select_values('SELECT conname FROM pg_constraint WHERE condeferrable OR NOT convalidated') }

      expect { sanitize }.not_to change(&deferrable)
      expect { connection.transaction(requires_new: true) { connection.execute('UPDATE rsvps SET event_id = 1') } }
        .to raise_error(ActiveRecord::InvalidForeignKey)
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
    long, empty, missing = create_list(:event, 3)
    ActionText::RichText.where(record: long).update_all(body: 'x' * 1.megabyte)
    ActionText::RichText.where(record: empty).update_all(body: '')
    ActionText::RichText.where(record: missing).update_all(body: nil)
    texts = [ long, empty, missing ].map { |event| event.rich_text_body.id }

    sanitize

    lengths = ActionText::RichText.where(id: texts).order(:id).pluck(Arel.sql('length(body)'))
    expect(lengths).to match([ be_between(1_900, 2_000), 0, nil ])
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
    MaintenanceRun.create!(task: 'events:archive', started_at: Time.current)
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

    expect { sanitize }.to raise_error(described_class::Error, /refused a statement/) { |error|
      expect(error.message).not_to include('DETAIL')
    }
    expect(rsvp.reload.name).to eq('Jane Doe')
    expect(rsvp.event.reload.title).to eq(title)
  end
end
