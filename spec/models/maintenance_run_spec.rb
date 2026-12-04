require 'rails_helper'

RSpec.describe MaintenanceRun do
  before { allow(Rails.error).to receive(:report) }

  def record(task = 'images:purge', dry_run: false, success: true, &block)
    described_class.record(task, dry_run:, &block || -> { double(success?: success, to_h: { dry_run:, deleted: 3 }) })
  end

  it 'records a successful run with its counts and returns the result' do
    travel_to Time.zone.local(2026, 12, 4, 4, 17) do
      expect(record).to be_success
    end

    expect(described_class.sole).to have_attributes(task: 'images:purge', dry_run: false, outcome: 'succeeded',
      started_at: Time.zone.local(2026, 12, 4, 4, 17), counts: { 'deleted' => 3 }, error: nil)
    expect(described_class.sole).to be_finished
    expect(Rails.error).not_to have_received(:report)
  end

  it 'flags dry runs and never reports them' do
    record(dry_run: true, success: false)

    expect(described_class.sole).to have_attributes(dry_run: true, outcome: 'failed')
    expect(Rails.error).not_to have_received(:report)
  end

  it 'records a result that did not succeed as failed, and reports only the first of a streak' do
    record(success: false)
    record(success: false)

    expect(described_class.pluck(:outcome)).to eq(%w[failed failed])
    expect(Rails.error).to have_received(:report).once.with(
      an_instance_of(described_class::Failure).and(having_attributes(message: 'images:purge failed; see the admin Maintenance page')),
      handled: true, context: { task: 'images:purge', maintenance_run_id: described_class.minimum(:id) }
    )

    record
    record(success: false)
    expect(Rails.error).to have_received(:report).twice
  end

  it 'records an exception by its class alone, reports it, and raises it again' do
    error = ActiveRecord::StatementInvalid.new('value from a description')

    expect { record { raise error } }.to raise_error(error)

    expect(described_class.sole).to have_attributes(outcome: 'failed', error: 'ActiveRecord::StatementInvalid', counts: {})
    expect(Rails.error).to have_received(:report).with(error, handled: true, context: hash_including(task: 'images:purge'))
  end

  it 'records a safety stop with its own message' do
    expect { record { raise described_class::SafetyStop, '3 of 500 candidates are not due' } }
      .to raise_error(described_class::SafetyStop)

    expect(described_class.sole).to have_attributes(outcome: 'stopped',
      error: 'MaintenanceRun::SafetyStop: 3 of 500 candidates are not due')
    expect(Rails.error).to have_received(:report).once
  end

  it 'leaves a run killed mid-way unfinished' do
    expect { record { raise SignalException, 'TERM' } }.to raise_error(SignalException)

    expect(described_class.sole).to have_attributes(outcome: nil, finished_at: nil)
  end

  it 'keeps a year of runs' do
    travel_to(366.days.ago) { record }
    travel_to(364.days.ago) { record }

    record

    expect(described_class.count).to eq(2)
    expect(described_class.minimum(:started_at)).to be_within(1.minute).of(364.days.ago)
  end

  describe 'Honeybadger check-ins' do
    before { allow(Honeybadger).to receive(:check_in) }

    it 'checks in after a successful real run when its variable is set' do
      stub_const('ENV', ENV.to_h.merge('HONEYBADGER_CHECKIN_IMAGES_PURGE' => 'abc123'))

      record
      record(success: false)
      record(dry_run: true)

      expect(Honeybadger).to have_received(:check_in).once.with('abc123')
    end

    it 'does nothing when the variable is not set' do
      record

      expect(Honeybadger).not_to have_received(:check_in)
    end
  end
end
