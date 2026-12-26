# frozen_string_literal: true

# What DevelopmentDataSanitizer does with every column of a production copy.
# A column is listed next to the SQL that rewrites it, so the list cannot claim
# a column is handled when it is not. Each table is either DELETE_ROWS or a hash:
#
#   keep:    holds nothing personal and nothing that grants access
#   replace: column => SQL expression, derived from the row's id so that a
#            second run writes the same values
#   clear:   set to NULL
#
# A new column must be added here: the sanitizer refuses a database holding a
# table or column it does not know, and its spec compares this with the schema.
module DevelopmentDataClassification
  DELETE_ROWS = :delete_rows

  # Children before parents. The pull never copies the uploaded photos, and the
  # replaced descriptions no longer mention them, so their rows would only hold
  # production object keys and file names.
  DELETED_TABLES = [
    "recent_event_creations", # Digests of client addresses, useful for two hours.
    "active_storage_attachments",
    "active_storage_variant_records",
    "active_storage_blobs",
    "image_uploads"
  ].freeze

  # Every column that holds an event's id, moved to the ids in new_event_ids.
  EVENT_ID_UPDATES = {
    "events" => "UPDATE events t SET id = n.new_id FROM new_event_ids n WHERE t.id = n.id",
    "action_text_rich_texts" =>
      "UPDATE action_text_rich_texts t SET record_id = n.new_id FROM new_event_ids n WHERE t.record_id = n.id AND record_type = 'Event'",
    "legacy_event_body_conflicts" =>
      "UPDATE legacy_event_body_conflicts t SET event_id = n.new_id FROM new_event_ids n WHERE t.event_id = n.id",
    "recent_event_creations" =>
      "UPDATE recent_event_creations t SET event_id = n.new_id FROM new_event_ids n WHERE t.event_id = n.id",
    "rsvps" => "UPDATE rsvps t SET event_id = n.new_id FROM new_event_ids n WHERE t.event_id = n.id"
  }.freeze

  FIRST_NAMES = %w[
    Avery Blair Casey Dakota Ellis Finley Greer Harper Indigo Jordan
    Kai Logan Morgan Nova Oakley Parker Quinn Reese Sage Tatum
  ].freeze
  LAST_NAMES = %w[
    Alvarez Bennett Castillo Donovan Esparza Fairbanks Garrity Holloway Iverson
  ].freeze
  TITLES = [ "Garden party", "Board game night", "Potluck dinner", "Birthday party", "Picnic", "Book club" ].freeze

  LOREM = "lorem ipsum dolor sit amet consectetur adipiscing elit sed do eiusmod tempor "
  MAXIMUM_TEXT_LENGTH = 2_000

  class << self
    def tables
      @tables ||= rewritten_tables.merge(DELETED_TABLES.index_with(DELETE_ROWS)).freeze
    end

    private

    def rewritten_tables
      {
        "action_text_rich_texts" => {
          keep: %w[id created_at name record_id record_type updated_at],
          replace: { "body" => filler("body") }
        },
        "events" => events,
        "legacy_event_body_conflicts" => {
          keep: %w[id action_text_updated_at created_at event_id event_updated_at],
          replace: { "body" => filler("body") }
        },
        "maintenance_runs" => {
          keep: %w[id counts dry_run finished_at outcome overdue_notified_at started_at task],
          # A safety stop names the event it stopped at.
          clear: %w[error]
        },
        "rsvps" => rsvps,
        "spam_review_statuses" => {
          keep: %w[id consecutive_failures failing_since last_failed_at last_succeeded_at],
          clear: %w[last_error]
        }
      }
    end

    # admin_token, public_number and legacy_hashid each open a real event's
    # page in production, so none may survive. legacy_hashid can be computed from
    # the id, so DevelopmentDataSanitizer has already given every event a new one.
    def events
      {
        keep: %w[
          id archived_at created_at date ends_at published show_rsvp_names spam_at spam_decided_at
          spam_score spam_source spam_verdict_hidden starts_at time_zone updated_at
        ],
        replace: {
          "title" => "#{pick(TITLES, 'id')} || ' ' || id::text",
          "admin_token" => "md5(id::text || 'admin-token')::uuid::text",
          # 48 bits, like the column's default. The id fills the low half, which
          # keeps the numbers unique.
          "public_number" => "('x' || left(md5(id::text || 'public-number'), 4))::bit(16)::bigint * 4294967296 + id"
        },
        clear: %w[legacy_hashid]
      }
    end

    def rsvps
      {
        keep: %w[id created_at event_id response updated_at],
        replace: { "name" => "#{pick(FIRST_NAMES, 'id')} || ' ' || #{pick(LAST_NAMES, 'id * 7')}" }
      }
    end

    def pick(values, seed)
      "(ARRAY[#{values.map { |value| "'#{value}'" }.join(', ')}])[(#{seed}) % #{values.length} + 1]"
    end

    # As long as the text it replaces, up to a limit: descriptions with pasted
    # images run to megabytes.
    def filler(column)
      repetitions = MAXIMUM_TEXT_LENGTH / LOREM.length + 1
      "CASE WHEN #{column} IS NOT NULL THEN " \
        "left(repeat('#{LOREM}', #{repetitions}), least(length(#{column}), #{MAXIMUM_TEXT_LENGTH})) END"
    end
  end
end
