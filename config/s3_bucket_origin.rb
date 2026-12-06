# The origin a browser uploads to when it PUTs straight to an S3 bucket in
# us-east-1, for the Content Security Policy's connect-src. The AWS SDK
# addresses a bucket whose name contains dots by path, because the dots break
# the wildcard TLS certificate, and any other bucket by virtual host.
#
# This assumes the SDK's default endpoint settings: the global s3.amazonaws.com
# host, no dual-stack or transfer acceleration. Setting
# AWS_S3_US_EAST_1_REGIONAL_ENDPOINT=regional or AWS_USE_DUALSTACK_ENDPOINT
# would change the host and block uploads; spec/config/s3_bucket_origin_spec.rb
# checks the default against the real SDK.
module S3BucketOrigin
  BUCKET_NAME = /\A[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]\z/

  def self.for(bucket)
    # A stray space or newline in S3_BUCKET would split the CSP source in two.
    raise ArgumentError, "Invalid S3 bucket name: #{bucket.inspect}" unless BUCKET_NAME.match?(bucket)

    if bucket.include?(".")
      "https://s3.amazonaws.com/#{bucket}/"
    else
      "https://#{bucket}.s3.amazonaws.com/"
    end
  end
end
