require 'rails_helper'

RSpec.describe 'Images in event descriptions', type: :request do
  it 'links them through the app, which sends the file itself' do
    blob = ActiveStorage::Blob.create_and_upload!(
      io: File.open(Rails.root.join('spec/fixtures/files/party.png')), filename: 'party.png', content_type: 'image/png'
    )
    event = create(:event)
    event.update!(body: %(<action-text-attachment sgid="#{blob.attachable_sgid}"></action-text-attachment>))

    get event_path(event)

    src = URI(Nokogiri::HTML(response.body).at_css('action-text-attachment img')['src'])
    expect(src.host).to eq('www.example.com')
    expect(src.path).to start_with('/rails/active_storage/blobs/proxy/')

    get src.path
    expect(response).to have_http_status(:ok)
    expect(response.body.b).to eq(File.binread(Rails.root.join('spec/fixtures/files/party.png')))
  end
end
