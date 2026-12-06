require 'rails_helper'

RSpec.describe 'Archived events', type: :request do
  let!(:event) do
    create(:event, title: 'Birthday at 12 Example Street', date: 13.months.ago.to_date, created_at: 14.months.ago).tap do |event|
      create(:rsvp, event:, name: 'Jane Doe', response: 'yes')
      create(:rsvp, event:, name: 'John Doe', response: 'maybe')
      event.archive!
    end
  end
  let(:rsvp) { event.rsvps.first }

  def expect_archived
    expect(response).to have_http_status(:gone)
    expect(response.media_type).to eq('text/html')
    expect(response.headers['X-Robots-Tag']).to eq('noindex, nofollow')
    expect(response.body).to include('This event has been archived')
    expect(response.body).not_to include('Archived RSVP')
  end

  it 'tells guests the event was archived, on its current and former URLs' do
    get event_path(event)
    expect_archived

    event.update_column(:legacy_hashid, event.hashid)
    get "/#{event.legacy_hashid}-birthday-at-12-example-street"
    expect_archived
  end

  it 'has no calendar file' do
    get calendar_event_path(event, format: :ics)
    expect_archived
  end

  it 'takes no more RSVPs and deletes none' do
    expect { post event_rsvps_path(event), params: { rsvp: { name: 'Late guest' }, commit: 'Yes' } }.not_to change(Rsvp, :count)
    expect_archived

    expect { delete event_rsvp_path(event, rsvp) }.not_to change(Rsvp, :count)
    expect_archived
  end

  it 'takes no RSVP for an event archived after the guest opened it' do
    open_event = create(:event, date: 13.months.ago.to_date, created_at: 14.months.ago)
    allow(Event).to receive(:find_by_link_id!).and_wrap_original do |find, *args|
      find.call(*args).tap { Event.find(it.id).archive! }
    end

    expect { post event_rsvps_path(open_event), params: { rsvp: { name: 'Late guest' }, commit: 'Yes' } }.not_to change(Rsvp, :count)
    expect_archived
  end

  it 'shows its organizer how many guests responded, without names or anything to change' do
    get event_admin_path(event, event.admin_token)

    expect(response).to have_http_status(:ok)
    expect(response.headers['X-Robots-Tag']).to eq('noindex, nofollow')
    page = Nokogiri::HTML(response.body)
    expect(page.at_css('h1').text).to eq('This event has been archived')
    expect(page.at_css('p').text.squish).to start_with("Your event took place on #{event.date.to_fs(:week_day_and_date)}.")
    expect(page.css('li').map { it.text.squish }).to eq([ 'Yes: 1', 'Maybe: 1', 'No: 0' ])
    expect(response.body).not_to include('Archived RSVP', 'Edit event', event.admin_token, 'Unpublish')
    expect(page.css('form')).to be_empty
  end

  it 'does not tell its organizer that an event dated in the future took place' do
    far_future = create(:event, date: Date.new(2206, 1, 1), created_at: 6.years.ago).tap(&:archive!)

    get event_admin_path(far_future, far_future.admin_token)

    paragraph = Nokogiri::HTML(response.body).at_css('p').text.squish
    expect(paragraph).to start_with("Your event was set on #{far_future.date.to_fs(:week_day_and_date)}.")
    expect(paragraph).to include('or five years after it was created')
  end

  it 'refuses every organizer change' do
    get edit_event_admin_path(event, event.admin_token)
    expect_archived

    patch event_admin_path(event, event.admin_token), params: { event: { title: 'New title' } }
    expect_archived

    post toggle_publish_event_admin_path(event, event.admin_token)
    expect_archived

    patch event_admin_rsvp_path(event, event.admin_token, rsvp), params: { rsvp: { name: 'Jane', response: 'no' } }
    expect_archived

    delete event_admin_rsvp_path(event, event.admin_token, rsvp)
    expect_archived

    delete event_admin_path(event, event.admin_token)
    expect_archived

    expect(event.reload).to have_attributes(title: 'Archived event', published: true)
    expect(event.rsvps.pluck(:name, :response)).to contain_exactly([ 'Archived RSVP', 'yes' ], [ 'Archived RSVP', 'maybe' ])
  end

  context 'when the event is archived while its organizer edits it' do
    let(:open_event) do
      create(:event, title: 'Garden party', date: 13.months.ago.to_date, created_at: 14.months.ago).tap do |event|
        create(:rsvp, event:, name: 'Jane Doe')
      end
    end

    before do
      allow(Event).to receive(:find_by_link_id!).and_wrap_original do |find, *args|
        find.call(*args).tap { Event.find(it.id).archive! }
      end
    end

    it 'keeps the archived text' do
      patch event_admin_path(open_event, open_event.admin_token), params: { event: { title: 'Garden party, take two' } }

      expect_archived
      expect(open_event.reload.title).to eq(Event::ARCHIVED_TITLE)
    end

    it 'keeps the archived guest names' do
      rsvp = open_event.rsvps.sole
      patch event_admin_rsvp_path(open_event, open_event.admin_token, rsvp), params: { rsvp: { name: 'Jane Doe' } }

      expect_archived
      expect(rsvp.reload.name).to eq(Rsvp::ARCHIVED_NAME)
    end
  end

  it 'still needs the organizer token' do
    get event_admin_path(event, 'wrong-token')

    expect(response).to have_http_status(:not_found)
  end

  it 'is badged on the admin dashboard, keeping its RSVP count' do
    get admin_events_path, headers: dashboard_headers

    row = Nokogiri::HTML(response.body).css('tbody tr').find { it.text.include?('Archived event') }
    expect(row.text.squish).to include('Archived event archived')
    expect(row.css('td')[2].text.squish).to eq('2')
  end
end
