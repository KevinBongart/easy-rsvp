module Admin
  # The site-wide admin pages, behind HTTP Basic (ADMIN_USER and
  # ADMIN_PASSWORD). Organizer tokens never grant access here.
  class BaseController < ApplicationController
    http_basic_authenticate_with name: ENV["ADMIN_USER"], password: ENV["ADMIN_PASSWORD"]

    private

    # Each admin page shows the nightly task and Jev alerts. Loading a page
    # also sends the one Honeybadger notice for a task found overdue, which
    # nothing else would notice while there is only one nightly task.
    def load_admin_alerts
      @nightly_tasks = NightlyTask.all
      @nightly_tasks.each(&:notify_if_overdue)
      @spam_review_status = SpamReviewStatus.current
    end
  end
end
