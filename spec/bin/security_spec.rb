require "spec_helper"

load File.expand_path("../../bin/security", __dir__) unless defined?(Security::Check)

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
end
