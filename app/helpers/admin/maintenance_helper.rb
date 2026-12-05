module Admin::MaintenanceHelper
  IMAGE_REASONS = {
    "operator_spam" => "spam you marked",
    "automatic_spam" => "automatically flagged spam",
    "unattached_upload" => "unattached uploads",
    "unreferenced_legacy_upload" => "unreferenced legacy uploads"
  }.freeze

  def maintenance_run_outcome(run)
    label, style = if run.succeeded? then [ "Succeeded", "success" ]
    elsif run.failed? then [ "Failed", "danger" ]
    elsif run.stopped? then [ "Stopped", "danger" ]
    else [ "Did not finish", "warning" ]
    end
    tag.span(label, class: "badge text-bg-#{style}")
  end

  # One sentence per run, from its counts. Each task records its own counts;
  # one it does not know yet is listed as recorded.
  def maintenance_run_summary(run)
    return run.error.to_s unless run.finished? && run.counts.present?

    case run.task
    when "images:purge" then image_purge_summary(run.counts, dry_run: run.dry_run?)
    else run.counts.map { |name, value| "#{name.humanize(capitalize: false)}: #{value}" }.join(", ")
    end
  end

  # Example: "Deleted 50 images (12.3 MB): 41 unattached uploads, 9
  # unreferenced legacy uploads. Kept 2 still used elsewhere. Reached the
  # 50-image cap."
  def image_purge_summary(counts, dry_run: false)
    deleted = counts["deleted_blobs"].values.sum
    sentences = [ deleted.zero? ? "Nothing to delete." : "#{dry_run ? 'Would delete' : 'Deleted'} #{pluralize(deleted, 'image')} " \
      "(#{number_to_human_size(counts['deleted_bytes'])}): #{image_reason_counts(counts['deleted_blobs'])}." ]
    sentences << "Kept #{counts['kept_shared_blobs']} still used elsewhere." if counts["kept_shared_blobs"].positive?
    sentences << "#{pluralize(counts['failed_deletes'], 'stored file')} could not be deleted." if counts["failed_deletes"].positive?
    sentences << "Reached the #{ImageCleanup::MAXIMUM_BLOBS_PER_RUN}-image cap." if counts["limit_reached"]
    sentences.join(" ")
  end

  def image_reason_counts(counts_by_reason)
    counts_by_reason.select { |_, count| count.positive? }.map { |reason, count| "#{count} #{image_reason(reason)}" }.join(", ")
  end

  def image_reason(reason) = IMAGE_REASONS.fetch(reason, reason.humanize(capitalize: false))

  def maintenance_duration(run)
    run.duration ? "#{number_with_delimiter(run.duration.round)} s" : "–"
  end
end
