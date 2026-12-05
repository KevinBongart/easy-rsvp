require 'rails_helper'
require 'rake'

RSpec.describe 'events:archive' do
  before(:all) do
    Rails.application.load_tasks unless Rake::Task.task_defined?('events:archive')
  end

  let(:task) { Rake::Task['events:archive'] }

  after { task.reenable }

  def past_event
    create(:event, title: 'Birthday at 12 Example Street', date: 13.months.ago.to_date, created_at: 14.months.ago).tap do |event|
      create(:rsvp, event:, name: 'Jane Doe')
    end
  end

  it 'archives due events and prints a one-line summary of counts' do
    event = past_event

    expect { task.invoke }.to output(
      "events:archive due_events=1 archived_events=1 archived_rsvps=1 skipped_events=0 failed_events=0\n"
    ).to_stdout
    expect(event.reload).to be_archived
    expect(MaintenanceRun.sole).to have_attributes(task: 'events:archive', dry_run: false, outcome: 'succeeded')
    expect(MaintenanceRun.sole.counts).to eq('due_events' => 1, 'archived_events' => 1, 'archived_rsvps' => 1,
      'skipped_events' => 0, 'failed_events' => 0)
  end

  it 'records a run stopped by its safety check, and exits non-zero' do
    allow(EventArchival).to receive(:run).and_raise(MaintenanceRun::SafetyStop, '1 of the 1 events picked are not due')
    allow(Rails.error).to receive(:report)

    expect { task.invoke }.to raise_error(MaintenanceRun::SafetyStop)
    expect(MaintenanceRun.sole).to have_attributes(task: 'events:archive', outcome: 'stopped',
      error: 'MaintenanceRun::SafetyStop: 1 of the 1 events picked are not due')
  end

  it 'only counts what it would archive with DRY_RUN=1, printing no event content' do
    event = past_event
    stub_const('ENV', ENV.to_h.merge('DRY_RUN' => '1'))

    expect { task.invoke }.to output(
      "events:archive dry_run due_events=1 archived_events=1 archived_rsvps=1 skipped_events=0 failed_events=0\n"
    ).to_stdout
    expect(event.reload).not_to be_archived
    expect(MaintenanceRun.sole).to have_attributes(task: 'events:archive', dry_run: true, outcome: 'succeeded')
  end

  it 'exits non-zero when an event could not be archived' do
    result = EventArchival::Result.new(dry_run: false, due_events: 1, archived_events: 0, archived_rsvps: 0, skipped_events: 0, failed_events: 1)
    allow(EventArchival).to receive(:run).and_return(result)

    expect { task.invoke }.to raise_error(SystemExit) { |error| expect(error.status).to eq(1) }
      .and output(/failed_events=1/).to_stdout
  end

  it 'is scheduled nightly by Dokku before images:purge, one run at a time' do
    cron = JSON.parse(Rails.root.join('app.json').read).fetch('cron')

    expect(cron.first).to eq({ 'command' => 'bin/rails events:archive', 'schedule' => '47 3 * * *', 'concurrency_policy' => 'forbid' })
    expect(cron.map { it['command'] }).to eq([ 'bin/rails events:archive', 'bin/rails images:purge' ])
  end
end
