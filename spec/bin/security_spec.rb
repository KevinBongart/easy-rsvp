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
      Security::Finding.new(package: "puma", version: "8.1.2", advisory: "GHSA-3", title: "Leak", url: nil,
        patched: [ ">= 7.2.4, < 8.0.0", ">= 8.1.3" ])
    end

    def proposed?(title)
      allow(Security::Fix).to receive(:pull_requests).and_return([ { "title" => title } ])
      Security::Fix.proposed_by_bot?(finding)
    end

    it "leaves an update to Dependabot or Renovate when theirs fixes the advisory" do
      expect(proposed?("Bump puma from 8.1.2 to 8.1.5")).to be(true)
      expect(proposed?("Update dependency puma to v8.1.5 [SECURITY]")).to be(true)
    end

    it "does not count an update that stays vulnerable, or one to another gem" do
      expect(proposed?("Bump puma from 8.1.1 to 8.1.2")).to be(false)
      expect(proposed?("Bump puma-dev from 8.1.2 to 8.1.5")).to be(false)
    end
  end
end
