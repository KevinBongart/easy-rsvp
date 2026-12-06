require 'rails_helper'

RSpec.describe 'Admin maintenance page', type: :request do
  before { allow(Rails.error).to receive(:report) }

  def page_html
    Nokogiri::HTML(response.body)
  end

  def run(outcome, at:, dry_run: false, counts: {}, error: nil)
    MaintenanceRun.create!(task: 'images:purge', dry_run:, started_at: at, finished_at: (at + 14.seconds if outcome), outcome:, counts:, error:)
  end

  def purge_counts(deleted: {}, due: {})
    {
      deleted_blobs: deleted, deleted_bytes: 12_300_000, kept_shared_blobs: 2, failed_deletes: 0, limit_reached: true,
      due_blobs: due.transform_values(&:first), due_bytes: due.transform_values(&:last)
    }
  end

  it 'requires HTTP Basic authentication' do
    get admin_maintenance_path
    expect(response).to have_http_status(:unauthorized)

    get admin_maintenance_path, headers: { 'HTTP_AUTHORIZATION' => ActionController::HttpAuthentication::Basic.encode_credentials('spec-admin', 'wrong') }
    expect(response).to have_http_status(:unauthorized)
  end

  it 'does not accept an event organizer token as credentials' do
    event = create(:event)

    get admin_maintenance_path, headers: { 'HTTP_AUTHORIZATION' => ActionController::HttpAuthentication::Basic.encode_credentials('spec-admin', event.admin_token) }

    expect(response).to have_http_status(:unauthorized)
  end

  it 'renders before any run, with tabs to the events page' do
    get admin_maintenance_path, headers: dashboard_headers

    expect(response).to have_http_status(:ok)
    expect(page_html.at_css('title').text.squish).to eq('Maintenance · Easy RSVP')
    expect(page_html.css('.nav-tabs a').map { [ it.text, it['href'], it['aria-current'] ] })
      .to eq([ [ 'Events', admin_events_path, nil ], [ 'Maintenance', admin_maintenance_path, 'page' ] ])
    expect(page_html.at_css('#nightly-task-images-purge').text.squish).to include('Last success: never', 'none recorded yet')
    expect(response.body).to include('Counted by each <code>images:purge</code> run; none has finished yet.')
    expect(page_html.css('.alert-danger')).to be_empty
    expect(page_html.text.squish).to include('Release: unknown', "Rails #{Rails.version}")
  end

  it 'shows event archiving: its runs and how many events are still due' do
    freeze_time
    create_list(:event, 3, date: 13.months.ago.to_date, created_at: 14.months.ago)
    create(:event, date: 13.months.ago.to_date, created_at: 14.months.ago).archive!
    MaintenanceRun.create!(task: 'events:archive', dry_run: false, started_at: 1.hour.ago, finished_at: 1.hour.ago + 3.seconds,
      outcome: :succeeded, counts: { due_events: 4, archived_events: 1, archived_rsvps: 1_200, skipped_events: 0, failed_events: 0 })

    get admin_maintenance_path, headers: dashboard_headers

    task = page_html.at_css('#nightly-task-events-archive')
    expect(task.text.squish).to include('Archives events a year after they took place, at most 500 a night')
    expect(task.at_css('.run-summary').text.squish).to eq('Archived 1 of 4 due events (1,200 RSVPs).')
    pending = page_html.at_css('section[aria-labelledby="pending-work-heading"]').text.squish
    expect(pending).to include('3 events took place, and were created, more than a year ago (or were created more than 5 years ago) and are not archived yet, ' \
      'about 1 night at 500 a night.',
      '1 event archived so far.')
  end

  it 'counts events created by spam source over a day, a week, 30 days and 12 months' do
    freeze_time
    { 2.hours.ago => nil, 3.days.ago => 'automatic', 20.days.ago => 'operator', 200.days.ago => 'cleared', 400.days.ago => nil }
      .each do |created_at, spam_source|
        event = create(:event, created_at:)
        spam_at = created_at if %w[automatic operator].include?(spam_source)
        event.update_columns(spam_source:, spam_at:)
      end

    get admin_maintenance_path, headers: dashboard_headers

    table = page_html.at_css('section[aria-labelledby="health-heading"] table')
    expect(table.css('thead th').map { it.text.squish })
      .to eq([ 'Events created', 'Last 24 hours', 'Last 7 days', 'Last 30 days', 'Last 12 months' ])
    expect(table.css('tbody tr').map { it.text.squish }).to eq([
      'All 1 2 3 4',
      'Flagged as spam automatically (rules or Jev) 0 1 1 1',
      'Marked as spam by you 0 0 1 1',
      'Marked as not spam by you 0 0 0 1'
    ])
  end

  it 'counts a dry run until the first real run, and says the last run was only a dry run' do
    freeze_time
    run(:succeeded, at: 2.hours.ago, dry_run: true, counts: purge_counts(due: { 'unattached_upload' => [ 120, 5_000_000 ] }))

    get admin_maintenance_path, headers: dashboard_headers

    task = page_html.at_css('#nightly-task-images-purge').text.squish
    expect(task).to include('Last success: never', "Last run: no real run yet, only a dry run: Succeeded #{admin_time(2.hours.ago)}")
    pending = page_html.at_css('section[aria-labelledby="pending-work-heading"]').text.squish
    expect(pending).to include('Counted by the dry run of', '120 images (4.77 MB) still due, about 3 nights at 50 a night.')
    expect(page_html.css('.alert-danger')).to be_empty
  end

  it 'skips a newer dry run that never finished when counting what is due' do
    freeze_time
    run(:succeeded, at: 3.hours.ago, dry_run: true, counts: purge_counts(due: { 'unattached_upload' => [ 70, 1_000 ] }))
    run(nil, at: 1.hour.ago, dry_run: true)

    get admin_maintenance_path, headers: dashboard_headers

    pending = page_html.at_css('section[aria-labelledby="pending-work-heading"]').text.squish
    expect(pending).to include('Counted by the dry run of', '70 images')
  end

  it 'prefers a newer dry run count over an older real run count' do
    freeze_time
    run(:succeeded, at: 2.days.ago, counts: purge_counts(due: { 'unattached_upload' => [ 300, 1_000 ] }))
    run(:succeeded, at: 1.hour.ago, dry_run: true, counts: purge_counts(due: { 'unattached_upload' => [ 250, 1_000 ] }))

    get admin_maintenance_path, headers: dashboard_headers

    pending = page_html.at_css('section[aria-labelledby="pending-work-heading"]').text.squish
    expect(pending).to include('Counted by the dry run of', '250 images')
  end

  it 'shows a dash for tables PostgreSQL has not estimated yet' do
    allow_any_instance_of(Admin::MaintenanceReport).to receive(:largest_tables).and_return([ [ 'events', 8_192, nil ] ])

    get admin_maintenance_path, headers: dashboard_headers

    row = page_html.at_css('section[aria-labelledby="platform-heading"] tbody tr')
    expect(row.css('td').map { it.text.squish }).to eq([ '8 KB', '–' ])
  end

  it 'shows recent runs, what is still due, and activity, without event content' do
    freeze_time
    spam = create(:event, :spam, title: 'Peptides coupon code')
    create(:event, title: 'Neighborhood potluck', created_at: 2.days.ago).tap { it.update_columns(spam_score: 0.12) }
    create(:rsvp, name: 'Jane Doe', event: spam)
    run(:succeeded, at: 2.days.ago, counts: purge_counts(deleted: { 'unattached_upload' => 41, 'unreferenced_legacy_upload' => 9 }))
    run(:succeeded, at: 30.hours.ago, dry_run: true, counts: purge_counts)
    run(:succeeded, at: 1.day.ago, counts: purge_counts(
      deleted: { 'operator_spam' => 1 },
      due: { 'operator_spam' => [ 0, 0 ], 'automatic_spam' => [ 2, 2_000 ], 'unattached_upload' => [ 140, 30_000_000 ],
             'unreferenced_legacy_upload' => [ 870, 190_000_000 ] }
    ))
    run(:succeeded, at: 40.days.ago, counts: purge_counts)

    get admin_maintenance_path, headers: dashboard_headers

    rows = page_html.css('#nightly-task-images-purge .maintenance-run').map do |item|
      %w[started outcome duration summary].map { item.at_css(".run-#{it}").text.squish }
    end
    expect(rows).to eq([
      [ admin_time(1.day.ago), 'Succeeded', '14 s', 'Deleted 1 image (11.7 MB): 1 spam you marked. Kept 2 still used elsewhere. Reached the 50-image cap.' ],
      [ admin_time(30.hours.ago), 'Succeeded dry run', '14 s', 'Nothing to delete. Kept 2 still used elsewhere. Reached the 50-image cap.' ],
      [ admin_time(2.days.ago), 'Succeeded', '14 s',
        'Deleted 50 images (11.7 MB): 41 unattached uploads, 9 unreferenced legacy uploads. Kept 2 still used elsewhere. Reached the 50-image cap.' ]
    ])
    pending = page_html.at_css('section[aria-labelledby="pending-work-heading"]')
    expect(pending.text.squish).to include('1,012 images (210 MB) still due, about 21 nights at 50 a night.')
    expect(pending.css('tbody tr').map { it.text.squish }).to eq([
      'Spam you marked 0 0 Bytes', 'Automatically flagged spam 2 1.95 KB', 'Unattached uploads 140 28.6 MB', 'Unreferenced legacy uploads 870 181 MB'
    ])
    health = page_html.at_css('section[aria-labelledby="health-heading"]').text.squish
    expect(health).to include('Jev: off', 'Jev over the last 7 days: scored 1 event')
    expect(page_html.css('.alert-danger')).to be_empty
    expect(response.body).not_to include('Peptides', 'potluck', 'Jane Doe', spam.admin_token)
  end

  it 'shows a failed run, with its error, on both admin pages' do
    run(:succeeded, at: 2.days.ago)
    run(:failed, at: 1.day.ago, error: 'ActiveRecord::StatementInvalid')

    [ admin_maintenance_path, admin_events_path ].each do |path|
      get path, headers: dashboard_headers

      alert = page_html.at_css('#nightly-task-alert-images-purge')
      expect(alert.at_css('h2').text.squish).to eq('images:purge failed on its last run')
      expect(alert.text.squish).to include('failed: ActiveRecord::StatementInvalid', 'Last success:')
    end
    expect(page_html.at_css('#nightly-task-alert-images-purge a')['href']).to eq(admin_maintenance_path)
  end

  it 'shows a stopped run' do
    run(:stopped, at: 1.day.ago, error: 'MaintenanceRun::SafetyStop: 3 candidates are not due')

    get admin_maintenance_path, headers: dashboard_headers

    alert = page_html.at_css('#nightly-task-alert-images-purge').text.squish
    expect(alert).to include('images:purge stopped on its last run', 'was stopped by its safety check: MaintenanceRun::SafetyStop: 3 candidates are not due')
  end

  it 'shows an overdue task and reports it to Honeybadger once' do
    run(:succeeded, at: 3.days.ago)

    2.times { get admin_events_path, headers: dashboard_headers }
    get admin_maintenance_path, headers: dashboard_headers

    expect(page_html.at_css('#nightly-task-alert-images-purge').text.squish)
      .to include('images:purge is overdue', 'No run has succeeded for more than 2 days')
    expect(Rails.error).to have_received(:report).once.with(an_instance_of(MaintenanceRun::Overdue), handled: true, context: { task: 'images:purge' })
  end

  it 'says when an overdue task last started a run that never finished' do
    run(:succeeded, at: 4.days.ago)
    run(nil, at: 1.day.ago)

    get admin_maintenance_path, headers: dashboard_headers

    alert = page_html.at_css('#nightly-task-alert-images-purge').text.squish
    expect(alert).to include('images:purge is overdue', 'and never finished')
    expect(alert).not_to include('cron entry')
  end

  it 'warns about a PostgreSQL major below 18 and one past its end of life' do
    allow(ActiveRecord::Base.connection).to receive(:database_version).and_return(150_001)
    get admin_maintenance_path, headers: dashboard_headers
    expect(page_html.at_css('.alert-warning').text.squish)
      .to include('PostgreSQL 15.1 is older than 18', 'supported until November 11, 2027', 'docs/POSTGRESQL_UPGRADE.md')

    allow(ActiveRecord::Base.connection).to receive(:database_version).and_return(140_019)
    get admin_maintenance_path, headers: dashboard_headers
    expect(page_html.at_css('.alert-danger').text.squish).to include('PostgreSQL 14.19 is past its end of life (November 12, 2026)')

    allow(ActiveRecord::Base.connection).to receive(:database_version).and_return(180_003)
    get admin_maintenance_path, headers: dashboard_headers
    expect(page_html.css('.alert')).to be_empty
    expect(page_html.text.squish).to include('PostgreSQL 18.3 (supported until November 14, 2030)')
  end

  it 'shows the deployed release' do
    stub_const('ENV', ENV.to_h.merge('GIT_REV' => '5271e8a0b4c1d2e3f4a5b6c7d8e9f0a1b2c3d4e5'))

    get admin_maintenance_path, headers: dashboard_headers

    expect(page_html.text.squish).to include('Release: 5271e8a')
  end

  it 'keeps a constant, small number of queries as runs and events grow' do
    run(:succeeded, at: 1.day.ago, counts: purge_counts)
    get admin_maintenance_path, headers: dashboard_headers # warm templates and schema

    small = measure_request { get admin_maintenance_path, headers: dashboard_headers }
    30.times { |day| run(:succeeded, at: (day + 2).days.ago, counts: purge_counts) }
    create_list(:event, 20, created_at: 2.days.ago)
    SpamReviewStatus.record_failure!('SocketError')
    larger = measure_request { get admin_maintenance_path, headers: dashboard_headers }
    summary = [ request_metrics_summary(small, label: 'one run'), request_metrics_summary(larger, label: '31 runs, Jev failing') ].join("\n")

    # Jev failing adds the count of unreviewed events, for its alert.
    expect(larger.queries).to eq(small.queries + 1), summary
    expect(larger.queries).to be <= 20, summary
    expect(larger.duration).to be < 500, summary
  end

  def admin_time(time) = time.utc.to_fs(:utc_minutes)
end
