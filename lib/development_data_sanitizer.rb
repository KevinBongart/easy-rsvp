# frozen_string_literal: true

# Rewrites a production copy in the local development database so that it holds
# no names, event content, uploads or links that work in production.
# DevelopmentDataClassification decides what happens to each column.
#
# It runs as SQL in one transaction, so either every table is rewritten or none
# is, and it raises rather than leave something it does not recognize. The
# result is for one developer's machine, not for sharing: dates, time zones and
# response counts are real.
class DevelopmentDataSanitizer
  class Error < StandardError; end

  DEVELOPMENT_DATABASE = "events_development"
  LOOPBACK_ADDRESSES = [ "127.0.0.1", "::1" ].freeze
  # libpq reads these for anything database.yml leaves out, which could point
  # this process at a different server than the one the pull restored into.
  REDIRECTING_VARIABLES = %w[PGHOST PGHOSTADDR PGPORT PGSERVICE PGSERVICEFILE].freeze
  RAILS_TABLES = %w[ar_internal_metadata schema_migrations].freeze

  # Every table that stores rows, in any schema, with its columns.
  STORED_COLUMNS = <<~SQL
    SELECT CASE WHEN n.nspname = 'public' THEN c.relname ELSE n.nspname || '.' || c.relname END, a.attname
    FROM pg_class c
    JOIN pg_namespace n ON n.oid = c.relnamespace
    JOIN pg_attribute a ON a.attrelid = c.oid AND a.attnum > 0 AND NOT a.attisdropped
    WHERE c.relkind IN ('r', 'p', 'm', 'f')
      AND n.nspname <> 'information_schema' AND n.nspname NOT LIKE 'pg\\_%'
  SQL

  def sanitize!
    validate_target!

    connection.transaction(requires_new: true) do
      columns = stored_columns
      refuse_unclassified!(columns)
      DevelopmentDataClassification.tables.each do |table, plan|
        sql = statement(table, plan, columns.fetch(table, []))
        connection.execute(sql) if sql
      end
    end
  end

  # Public so that the pull can check before it contacts production.
  def validate_target!
    raise Error, "Refusing to sanitize outside the development Rails environment." unless Rails.env.development?

    redirecting = REDIRECTING_VARIABLES.select { |name| ENV[name].present? }
    raise Error, "Unset #{redirecting.join(', ')} first." if redirecting.any?

    database, address = connection.select_rows("SELECT current_database(), host(inet_server_addr())").first
    return if database == DEVELOPMENT_DATABASE && (address.nil? || LOOPBACK_ADDRESSES.include?(address))

    raise Error, "Refusing to sanitize anything except the local #{DEVELOPMENT_DATABASE} database."
  end

  private

  def connection
    ActiveRecord::Base.connection
  end

  def stored_columns
    connection.select_rows(STORED_COLUMNS)
      .group_by(&:first).transform_values { |rows| rows.map(&:last) }
      .except(*RAILS_TABLES)
  end

  def refuse_unclassified!(columns)
    unknown = columns.flat_map do |table, names|
      plan = DevelopmentDataClassification.tables[table]
      next [ table ] unless plan
      next [] if plan == DevelopmentDataClassification::DELETE_ROWS

      (names - classified_columns(plan)).map { |name| "#{table}.#{name}" }
    end
    return if unknown.empty?

    raise Error, "The database holds data DevelopmentDataClassification does not cover: #{unknown.sort.join(', ')}. " \
      "Update your checkout, or classify it there."
  end

  def classified_columns(plan)
    plan.fetch(:keep) + plan.fetch(:replace, {}).keys + plan.fetch(:clear, [])
  end

  # A production copy can predate a migration in this checkout, so columns it
  # does not have yet are skipped.
  def statement(table, plan, columns)
    return if columns.empty?
    return "DELETE FROM #{table}" if plan == DevelopmentDataClassification::DELETE_ROWS

    assignments = plan.fetch(:replace, {}).slice(*columns).map { |column, sql| "#{column} = #{sql}" }
    assignments += (plan.fetch(:clear, []) & columns).map { |column| "#{column} = NULL" }
    "UPDATE #{table} SET #{assignments.join(', ')}" if assignments.any?
  end
end
