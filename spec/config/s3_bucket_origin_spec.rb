require 'rails_helper'
require_relative '../../config/s3_bucket_origin'

RSpec.describe S3BucketOrigin do
  def direct_upload_url(bucket)
    configurations = { amazon: { service: 'S3', region: 'us-east-1', bucket:,
                                 access_key_id: 'test-access-key', secret_access_key: 'test-secret-key' } }
    ActiveStorage::Service.configure(:amazon, configurations)
      .url_for_direct_upload('example-key', expires_in: 5.minutes, content_type: 'image/png',
                                            content_length: 1, checksum: 'checksum')
  end

  it 'uses the path-style origin the AWS SDK issues for a bucket with dots' do
    origin = described_class.for('www.easy-rsvp.com')

    expect(origin).to eq('https://s3.amazonaws.com/www.easy-rsvp.com/')
    expect(direct_upload_url('www.easy-rsvp.com')).to start_with(origin)
  end

  it 'uses the virtual-hosted origin the AWS SDK issues for a bucket without dots' do
    bucket = 'easy-rsvp-production-106715214549-us-east-1-an'
    origin = described_class.for(bucket)

    expect(origin).to eq("https://#{bucket}.s3.amazonaws.com/")
    expect(direct_upload_url(bucket)).to start_with(origin)
  end

  it 'rejects a bucket name that would break the policy source' do
    expect { described_class.for(" easy-rsvp-production\n") }.to raise_error(ArgumentError, /Invalid S3 bucket name/)
    expect { described_class.for('www.easy-rsvp.com https://evil.example') }.to raise_error(ArgumentError)
  end
end
