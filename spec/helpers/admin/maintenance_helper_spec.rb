require 'rails_helper'

RSpec.describe Admin::MaintenanceHelper, type: :helper do
  describe '#event_archival_summary' do
    def counts(due:, archived:, rsvps: 0, skipped: 0, failed: 0)
      { 'due_events' => due, 'archived_events' => archived, 'archived_rsvps' => rsvps,
        'skipped_events' => skipped, 'failed_events' => failed }
    end

    it 'says there was nothing to archive when no event was due' do
      expect(helper.event_archival_summary(counts(due: 0, archived: 0))).to eq('Nothing to archive.')
    end

    it 'says none of the due events was archived when every one failed or was skipped' do
      expect(helper.event_archival_summary(counts(due: 2, archived: 0, skipped: 1, failed: 1)))
        .to eq('Archived none of 2 due events. Skipped 1 event no longer due. 1 event failed and is retried next night.')
      expect(helper.event_archival_summary(counts(due: 1, archived: 0, failed: 1), dry_run: true))
        .to eq('Would archive none of 1 due event. 1 event failed and is retried next night.')
    end

    it 'counts the archived events and their RSVPs' do
      expect(helper.event_archival_summary(counts(due: 4_813, archived: 500, rsvps: 4_102, failed: 2)))
        .to eq('Archived 500 of 4,813 due events (4,102 RSVPs). 2 events failed and are retried next night.')
    end
  end
end
