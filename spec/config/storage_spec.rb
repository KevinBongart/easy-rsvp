require 'rails_helper'
require 'open3'

RSpec.describe 'Active Storage configuration' do
  def amazon_bucket
    ActiveSupport::ConfigurationFile.parse(Rails.root.join('config/storage.yml')).dig('amazon', 'bucket')
  end

  it 'stores production files in the bucket S3_BUCKET names' do
    stub_const('ENV', ENV.to_h.merge('S3_BUCKET' => 'another-bucket'))

    expect(amazon_bucket).to eq('another-bucket')
  end

  it 'uses the private production bucket while S3_BUCKET is unset or blank' do
    stub_const('ENV', ENV.to_h.except('S3_BUCKET'))
    expect(amazon_bucket).to eq('easy-rsvp-production-106715214549-us-east-1-an')

    stub_const('ENV', ENV.to_h.merge('S3_BUCKET' => ''))
    expect(amazon_bucket).to eq('easy-rsvp-production-106715214549-us-east-1-an')
  end

  # The policy is built once at boot, so a bucket other than the default needs
  # its own process. spec/requests/security_headers_spec.rb covers the default,
  # which has no dots; this covers a dotted name, which the SDK addresses by path.
  it 'allows direct uploads to a bucket with dots once S3_BUCKET names one' do
    script = <<~'RUBY'
      require_relative 'config/environment'
      service = ActiveStorage::Service.configure(:amazon, ActiveSupport::ConfigurationFile.parse('config/storage.yml'))
      puts JSON.generate(
        policy: Rails.application.config.content_security_policy.build,
        upload_url: service.url_for_direct_upload('example-key', expires_in: 300, content_type: 'image/png',
                                                                 content_length: 1, checksum: 'checksum')
      )
    RUBY
    bucket = 'uploads.example.com'
    stdout, stderr, status = Open3.capture3(
      { 'RAILS_ENV' => 'test', 'SCOUT_MONITOR' => 'false', 'AWS_EC2_METADATA_DISABLED' => 'true',
        'S3_ACCESS_KEY_ID' => 'synthetic', 'S3_SECRET_ACCESS_KEY' => 'synthetic', 'S3_BUCKET' => bucket },
      'bundle', 'exec', 'ruby', '-e', script, chdir: Rails.root.to_s
    )
    expect(status.success?).to be(true), stderr
    result = JSON.parse(stdout.lines.last)

    allowed = result['policy'][/connect-src ([^;]+)/, 1].split.grep(/\Ahttps:/)
    expect(allowed).to eq([ "https://s3.amazonaws.com/#{bucket}/" ])
    expect(result['upload_url']).to start_with(allowed.first)
  end
end
