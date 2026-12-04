# A legacy events.body value that differed from the event's Action Text
# description when that column was removed (RemoveLegacyBodyFromEvents),
# kept for review.
class LegacyEventBodyConflict < ApplicationRecord
  belongs_to :event
end
