require 'rails_helper'

RSpec.describe NightlyTask do
  before { allow(Rails.error).to receive(:report) }

  def run(outcome, at:, dry_run: false)
    MaintenanceRun.create!(task: 'images:purge', dry_run:, started_at: at, finished_at: (at + 1.minute if outcome), outcome:)
  end

  def images_purge = described_class.all.find { it.name == 'images:purge' }

  it 'is healthy while its last run succeeded within two nights' do
    run(:failed, at: 3.days.ago)
    run(:succeeded, at: 26.hours.ago)

    expect(images_purge).to have_attributes(alert?: false, failing?: false, overdue?: false)
  end

  it 'has nothing to alert about before its first run' do
    expect(images_purge).to have_attributes(last_run: nil, last_success: nil, alert?: false)
  end

  it 'alerts when its last run failed or stopped' do
    run(:succeeded, at: 2.days.ago)
    run(:failed, at: 1.day.ago)
    expect(images_purge).to have_attributes(failing?: true, overdue?: false, alert?: true)

    run(:stopped, at: 1.hour.ago)
    expect(images_purge).to have_attributes(failing?: true, alert?: true)
  end

  it 'alerts when no run succeeded for more than two nights' do
    run(:succeeded, at: 51.hours.ago)
    expect(images_purge).to have_attributes(failing?: false, overdue?: true, alert?: true)

    run(nil, at: 27.hours.ago)
    expect(images_purge).to have_attributes(failing?: false, overdue?: true)
  end

  it 'ignores dry runs' do
    run(:succeeded, at: 3.days.ago)
    run(:failed, at: 2.hours.ago, dry_run: true)
    run(:succeeded, at: 1.hour.ago, dry_run: true)

    expect(images_purge.last_run.started_at).to be < 2.days.ago
    expect(images_purge).to have_attributes(failing?: false, overdue?: true)
  end

  describe '.notify_overdue' do
    it 'reports an overdue task once, until a newer success' do
      run(:succeeded, at: 3.days.ago)

      2.times { described_class.notify_overdue }

      expect(Rails.error).to have_received(:report).once.with(
        an_instance_of(MaintenanceRun::Overdue).and(having_attributes(message: /\Aimages:purge has not succeeded since \d{4}-\d\d-\d\d \d\d:\d\d UTC/)),
        handled: true, context: { task: 'images:purge' }
      )

      run(:succeeded, at: 1.hour.ago)
      travel_to(3.days.from_now) { described_class.notify_overdue }
      expect(Rails.error).to have_received(:report).twice
    end

    it 'reports runs killed night after night once' do
      run(:succeeded, at: 4.days.ago)

      [ 2.days.ago, 1.day.ago, 1.hour.ago ].each do |started_at|
        run(nil, at: started_at)
        described_class.notify_overdue
      end

      expect(Rails.error).to have_received(:report).once
    end

    it 'does not report a failing task again: its failure was reported' do
      run(:failed, at: 3.days.ago)

      described_class.notify_overdue

      expect(Rails.error).not_to have_received(:report)
    end

    it 'does not report a healthy task' do
      run(:succeeded, at: 1.day.ago)

      described_class.notify_overdue

      expect(Rails.error).not_to have_received(:report)
    end
  end
end
