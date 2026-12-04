module Admin
  # What the nightly tasks did, what they still have to do, and the health of
  # Jev and the platform. Counts only: no event content, names, or tokens.
  class MaintenanceController < BaseController
    before_action :check_nightly_tasks

    def show
      @report = Admin::MaintenanceReport.new(@nightly_tasks)
    end
  end
end
