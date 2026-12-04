class OrganizerEventsController < ApplicationController
  before_action :prevent_search_indexing
  before_action :set_event
  before_action :set_spam_verdict, only: %i[show edit update]

  def show
    return render_archived_summary if @event.archived?

    remember_managed_event
    @rsvps = @event.rsvps.persisted.order(:created_at, :id)
  end

  def edit
    remember_managed_event
  end

  def update
    if @event.update(event_params)
      redirect_to event_admin_path(@event, @event.admin_token), notice: "Your event was updated."
    else
      render :edit, status: :unprocessable_content
    end
  end

  def destroy
    @event.destroy
    redirect_to root_path, notice: "Event was successfully destroyed."
  end

  def toggle_publish
    @event.toggle!(:published)
    redirect_to event_admin_path(@event, @event.admin_token), notice: "Your event is now #{@event.published? ? 'live' : 'unpublished'}."
  end

  private

  def set_event
    hashid = event_hashid_from_param(params[:event_id])
    id = Event.decode_id(hashid)

    @event = Event.find_by!(id: id, admin_token: params[:admin_token])
    # Admin previews are read-only: they never unlock edits or deletion.
    preview = request.get? && admin_preview?
    return render_removed_event if @event.spam_locked? && !preview

    # Its organizer can still see what the event collected, and change nothing.
    render_archived_event if @event.archived? && action_name != "show"
  end

  def render_archived_summary
    @response_counts = @event.rsvps.group(:response).count
    render :archived
  end

  # Read before an update changes the text, so a failed edit still shows the
  # saved event's state. Confident spam looks like any other event.
  def set_spam_verdict
    verdict_hidden = @event.confidently_spam?
    @spam_notice_shown = @event.flagged_as_spam? && !verdict_hidden
    @shown_as_spam = @event.spam? && !verdict_hidden
  end

  # An operator previewing the page is not its organizer; remembering it
  # would show them the spam as live once the preview ends.
  def remember_managed_event
    ManagedEvents.remember(session, @event) unless admin_preview?
  end

  # Never trust parameters from the scary internet, only allow the white list through.
  def event_params
    params.require(:event).permit(:title, :date, :body, :show_rsvp_names, :schedule_enabled, :start_time, :end_time, :time_zone)
  end
end
