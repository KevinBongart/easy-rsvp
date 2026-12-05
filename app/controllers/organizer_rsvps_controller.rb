class OrganizerRsvpsController < OrganizerController
  before_action :set_rsvp

  def update
    # Under the lock Event#archive! holds, so a renamed guest cannot come
    # back after archiving.
    updated = @event.with_lock { !@event.archived? && @rsvp.update(rsvp_params) }
    return render_archived_event if @event.archived?

    if updated
      redirect_to event_admin_path(@event, @event.admin_token), notice: "The RSVP was updated."
    else
      redirect_to event_admin_path(@event, @event.admin_token), alert: "The RSVP could not be updated: #{@rsvp.errors.full_messages.join(', ')}"
    end
  end

  def destroy
    @rsvp.destroy

    redirect_to event_admin_path(@event, @event.admin_token), notice: "The RSVP was deleted."
  end

  private

  def set_rsvp
    @rsvp = @event.rsvps.find(params[:id])
  end

  def rsvp_params
    params.require(:rsvp).permit(:name, :response)
  end
end
