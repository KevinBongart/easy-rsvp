require "spec_helper"

load File.expand_path("../../bin/security", __dir__) unless defined?(Security::Fix)

RSpec.describe "bin/security" do
  describe "check" do
    def added(before, now) = Security::Check.compare("Vulnerable packages", before, now)

    it "fails only for what main does not already have" do
      existing = { [ "crass", "GHSA-1" ] => "crass 1.0.8: old news" }
      introduced = { [ "rack", "GHSA-2" ] => "rack 3.2.8: added by this branch" }

      expect { expect(added(existing, existing)).to eq([]) }.to output(/0 added, 1 already on main/).to_stdout
      expect { expect(added(existing, existing.merge(introduced))).to eq([ "rack 3.2.8: added by this branch" ]) }
        .to output(/1 added, 1 already on main/).to_stdout
    end
  end

  describe "fix" do
    let(:finding) do
      Security::Finding.new(package: "puma", version: "8.1.2", advisory: "GHSA-3", title: "Leak", url: nil, patched: [ ">= 8.1.3" ])
    end

    # `left` is what is still vulnerable with the pull request's lockfiles.
    def proposed?(author:, left:, fork: false)
      pull_request = { number: 1, author: { login: author }, headRefName: "update", isCrossRepository: fork }
      allow(Security).to receive(:run!).with("gh", "pr", "list", any_args).and_return(JSON.generate([ pull_request ]))
      allow(Security::Fix).to receive(:fetch).with("refs/pull/1/head").and_return("abc123")
      allow(Security).to receive(:with_files_of).with("abc123").and_yield("files")
      allow(Security).to receive(:dependency_findings).with("files").and_return(left)
      Security::Fix.proposed_by_bot?(finding)
    ensure
      %i[@pull_requests @bot_findings].each { |memo| Security::Fix.instance_variable_set(memo, nil) }
    end

    it "leaves an update to Dependabot or Renovate when theirs fixes the advisory" do
      expect(proposed?(author: "app/dependabot", left: {})).to be(true)
      expect(proposed?(author: "app/renovate", left: {})).to be(true)
      expect(proposed?(author: "app/dependabot", left: { finding.id => "puma 8.1.2" })).to be(false)
    end

    it "ignores pull requests from other people and from forks" do
      expect(proposed?(author: "stranger", left: {})).to be(false)
      expect(proposed?(author: "app/dependabot", left: {}, fork: true)).to be(false)
    end
  end
end
