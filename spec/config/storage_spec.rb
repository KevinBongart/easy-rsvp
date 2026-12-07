require 'rails_helper'
require 'open3'

RSpec.describe 'Active Storage configuration' do
  def amazon_bucket
    ActiveSupport::ConfigurationFile.parse(Rails.root.join('config/storage.yml')).dig('amazon', 'bucket')
  end

  def in_production
    allow(Rails).to receive(:env).and_return(ActiveSupport::EnvironmentInquirer.new('production'))
  end

  it 'stores production files in the bucket S3_BUCKET names' do
    in_production
    stub_const('ENV', ENV.to_h.merge('S3_BUCKET' => 'another-bucket'))

    expect(amazon_bucket).to eq('another-bucket')
  end

  it 'refuses to configure production storage while S3_BUCKET is unset or blank' do
    in_production

    stub_const('ENV', ENV.to_h.except('S3_BUCKET'))
    expect { amazon_bucket }.to raise_error(RuntimeError, 'S3_BUCKET must name the production Active Storage bucket')

    stub_const('ENV', ENV.to_h.merge('S3_BUCKET' => ' '))
    expect { amazon_bucket }.to raise_error(RuntimeError, 'S3_BUCKET must name the production Active Storage bucket')
  end

  it 'needs no bucket outside production, which stores files on disk' do
    stub_const('ENV', ENV.to_h.except('S3_BUCKET'))

    expect(amazon_bucket).to be_nil
  end

  # The policy is built once at boot, so each bucket needs its own process.
  # spec/requests/security_headers_spec.rb covers the spec bucket, which has no
  # dots and is addressed by its own host; the SDK addresses a dotted one by path.
  def boot_with_bucket(bucket)
    script = <<~'RUBY'
      require_relative 'config/environment'
      bucket = ActiveSupport::ConfigurationFile.parse('config/storage.yml').dig('amazon', 'bucket')
      upload_url = if bucket
        service = ActiveStorage::Service.configure(:amazon, ActiveSupport::ConfigurationFile.parse('config/storage.yml'))
        service.url_for_direct_upload('example-key', expires_in: 300, content_type: 'image/png',
                                                     content_length: 1, checksum: 'checksum')
      end
      puts JSON.generate(policy: Rails.application.config.content_security_policy.build, upload_url:)
    RUBY
    # Blank rather than unset, because Dotenv fills unset keys from a local .env.
    stdout, stderr, status = Open3.capture3(
      { 'RAILS_ENV' => 'test', 'SCOUT_MONITOR' => 'false', 'AWS_EC2_METADATA_DISABLED' => 'true',
        'S3_ACCESS_KEY_ID' => 'synthetic', 'S3_SECRET_ACCESS_KEY' => 'synthetic', 'S3_BUCKET' => bucket },
      'bundle', 'exec', 'ruby', '-e', script, chdir: Rails.root.to_s
    )
    expect(status.success?).to be(true), stderr
    result = JSON.parse(stdout.lines.last)
    [ result['policy'][/connect-src ([^;]+)/, 1].split.grep(/\Ahttps:/), result['upload_url'] ]
  end

  it 'allows direct uploads to a bucket with dots, by path' do
    allowed, upload_url = boot_with_bucket('uploads.example.com')

    expect(allowed).to eq([ 'https://s3.amazonaws.com/uploads.example.com/' ])
    expect(upload_url).to start_with(allowed.first)
  end

  it 'allows no bucket origin outside production without S3_BUCKET' do
    allowed, upload_url = boot_with_bucket('')

    expect(allowed).to be_empty
    expect(upload_url).to be_nil
  end
end
