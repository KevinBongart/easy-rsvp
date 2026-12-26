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
  # Where the pull restores production before it replaces the development database.
  IMPORT_DATABASE = "#{DEVELOPMENT_DATABASE}_import"
  FIRST_LOCAL_EVENT_ID = 1_000_000_000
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

  def sanitize!(database = DEVELOPMENT_DATABASE)
    validate_target!(database)

    connection.transaction(requires_new: true) do
      columns = stored_columns
      refuse_unclassified!(columns)
      renumber_events(columns)
      DevelopmentDataClassification.tables.each do |table, plan|
        sql = statement(table, plan, columns.fetch(table, []))
        connection.execute(sql) if sql
      end
    end
  rescue ActiveRecord::StatementInvalid => error
    # PostgreSQL quotes row values in its messages, so only the class is shown.
    raise Error, "PostgreSQL refused a statement (#{error.class}); nothing was changed."
  end

  # Production calls itself production, which would make Rails refuse to reset
  # the local copy.
  def sanitize_import!
    development = ActiveRecord::Base.connection_db_config
    ActiveRecord::Base.establish_connection(development.configuration_hash.merge(database: IMPORT_DATABASE))
    sanitize!(IMPORT_DATABASE)
    ActiveRecord::Base.connection_pool.internal_metadata[:environment] = "development"
  ensure
    ActiveRecord::Base.establish_connection(development) if development
  end

  # Public so that the pull can check before it contacts production.
  def validate_target!(expected = DEVELOPMENT_DATABASE)
    raise Error, "Refusing to sanitize outside the development Rails environment." unless Rails.env.development?

    redirecting = REDIRECTING_VARIABLES.select { |name| ENV[name].present? }
    raise Error, "Unset #{redirecting.join(', ')} first." if redirecting.any?

    database, address = connection.select_rows("SELECT current_database(), host(inet_server_addr())").first
    return if database == expected && (address.nil? || LOOPBACK_ADDRESSES.include?(address))

    raise Error, "Refusing to sanitize anything except the local #{expected} database."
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

  # An event's old link is computed from its id, so a kept id would lead back to
  # the real event. New ids are in random order, above any that production uses.
  # Events that already have one keep it when this runs again.
  def renumber_events(columns)
    updates = DevelopmentDataClassification::EVENT_ID_UPDATES.slice(*columns.keys)
    connection.execute(<<~SQL)
      CREATE TEMPORARY TABLE new_event_ids AS
      SELECT id, (SELECT greatest(max(id), #{FIRST_LOCAL_EVENT_ID}) FROM events) + row_number() OVER (ORDER BY random()) AS new_id
      FROM events WHERE id < #{FIRST_LOCAL_EVENT_ID}
    SQL
    with_deferred_event_keys(updates.keys) { updates.each_value { |sql| connection.execute(sql) } }
    restart_event_ids
    connection.execute("DROP TABLE new_event_ids")
  end

  # Unlike setval, RESTART is undone with the transaction.
  def restart_event_ids
    sequence, next_id = connection.select_rows("SELECT pg_get_serial_sequence('events', 'id'), max(id) + 1 FROM events").first
    connection.execute("ALTER SEQUENCE #{connection.quote_table_name(sequence)} RESTART WITH #{connection.quote(next_id)}") if next_id
  end

  # Lets events and the rows that point at them change one after the other. The
  # keys are checked before they become immediate again.
  def with_deferred_event_keys(tables)
    keys = tables.flat_map { |table| connection.foreign_keys(table) }.select { |key| key.to_table == "events" }
    set_key_timing(keys, "DEFERRABLE INITIALLY DEFERRED")
    yield
    connection.execute("SET CONSTRAINTS ALL IMMEDIATE")
    set_key_timing(keys, "NOT DEFERRABLE")
  end

  def set_key_timing(keys, timing)
    statements = keys.map do |key|
      "ALTER TABLE #{connection.quote_table_name(key.from_table)} ALTER CONSTRAINT #{connection.quote_column_name(key.name)} #{timing}"
    end
    statements.each { |sql| connection.execute(sql) }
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
