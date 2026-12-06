require 'rails_helper'

RSpec.describe 'Active Storage configuration' do
  def amazon_bucket
    ActiveSupport::ConfigurationFile.parse(Rails.root.join('config/storage.yml')).dig('amazon', 'bucket')
  end

  it 'stores production files in the bucket S3_BUCKET names' do
    stub_const('ENV', ENV.to_h.merge('S3_BUCKET' => 'easy-rsvp-production-106715214549-us-east-1-an'))

    expect(amazon_bucket).to eq('easy-rsvp-production-106715214549-us-east-1-an')
  end

  it 'keeps the original bucket while S3_BUCKET is unset or blank' do
    stub_const('ENV', ENV.to_h.except('S3_BUCKET'))
    expect(amazon_bucket).to eq('www.easy-rsvp.com')

    stub_const('ENV', ENV.to_h.merge('S3_BUCKET' => ''))
    expect(amazon_bucket).to eq('www.easy-rsvp.com')
  end
end
