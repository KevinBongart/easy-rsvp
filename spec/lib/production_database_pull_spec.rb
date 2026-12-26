require "spec_helper"
require "stringio"
require "tmpdir"
require_relative "../../lib/production_database_pull"

RSpec.describe ProductionDatabasePull do
  DatabaseConfig = Data.define(:adapter, :database, :host, :port, :username, :password)
  HashDatabaseConfig = Data.define(:adapter, :database, :host, :configuration_hash)

  class FakeCommandRunner
    attr_reader :calls
    attr_accessor :small_production_dump, :fail_archive_read, :fail_copy,
      :fail_production_restore, :on_command, :fail_remote_cleanup, :missing_gpg_key, :fail_encryption,
      :copied_dumps

    def initialize
      @calls = []
      @copied_dumps = []
    end

    def run!(*command, env: {}, own_group: false)
      calls << { command: command.map(&:to_s), env:, own_group: }
      executable = File.basename(command.first.to_s)
      on_command&.call(command.map(&:to_s))

      if executable == "scp"
        raise ProductionDatabasePull::CommandError.new(command.map(&:to_s), "copy broke") if fail_copy

        File.binwrite(command.last, "production" * (small_production_dump ? 1 : 200))
        copied_dumps << Pathname(command.last)
      elsif executable == "gpg"
        run_gpg(command.map(&:to_s))
      elsif executable == "pg_dump"
        file = command.find { |argument| argument.to_s.start_with?("--file=") }.to_s.delete_prefix("--file=")
        File.binwrite(file, "development" * 200)
      elsif executable == "pg_restore" && fail_production_restore && production_restore?(command)
        self.fail_production_restore = false
        raise ProductionDatabasePull::CommandError.new(command.map(&:to_s), "restore broke")
      elsif executable == "pg_restore" && fail_archive_read &&
          command.any? { |argument| argument.to_s.start_with?("--file=") }
        raise ProductionDatabasePull::CommandError.new(command.map(&:to_s), "archive read broke")
      end

      true
    end

    def run(*command, env: {})
      if fail_remote_cleanup && command.first.to_s == "ssh" && command.last.to_s.start_with?("rm -f -- ")
        calls << { command: command.map(&:to_s), env: }
        return false
      end

      run!(*command, env:)
    rescue ProductionDatabasePull::CommandError
      false
    end

    private

    def run_gpg(command)
      if command.include?("--encrypt") && command.last == File::NULL
        raise ProductionDatabasePull::CommandError.new(command, "no public key") if missing_gpg_key
      elsif command.include?("--encrypt")
        raise ProductionDatabasePull::CommandError.new(command, "encryption broke") if fail_encryption

        File.binwrite(output_argument(command), "encrypted")
      elsif command.include?("--decrypt")
        File.binwrite(output_argument(command), "production" * 200)
      end
    end

    def output_argument(command)
      command[command.index("--output") + 1]
    end

    def production_restore?(command)
      command.any? { |argument| argument.to_s.start_with?("--dbname=") } &&
        !command.last.to_s.include?("development-before")
    end
  end

  let(:temporary_directory) { Pathname(Dir.mktmpdir) }
  let(:postgres_bin) { temporary_directory.join("postgres-bin") }
  let(:backup_dir) { temporary_directory.join("backups") }
  let(:runner) { FakeCommandRunner.new }
  let(:output) { StringIO.new }
  let(:disconnect) { instance_double(Proc, call: true) }
  let(:sanitizer) { instance_double(DevelopmentDataSanitizer, validate_target!: nil, sanitize_import!: nil) }
  let(:database_config) do
    DatabaseConfig.new(
      adapter: "postgresql",
      database: "events_development",
      host: nil,
      port: nil,
      username: nil,
      password: nil
    )
  end
  let(:environment) do
    {
      "DOKKU_PG_SERVICE" => "easy-rsvp-db",
      "DOKKU_HOST" => "root@example.test",
      "BACKUP_GPG_RECIPIENT" => "backups@example.test",
      "PG_BIN" => postgres_bin.to_s
    }
  end

  before do
    FileUtils.mkdir_p(postgres_bin)
    described_class::POSTGRES_EXECUTABLES.each do |executable|
      path = postgres_bin.join(executable)
      FileUtils.touch(path)
      FileUtils.chmod(0o700, path)
    end
  end

  after do
    FileUtils.remove_entry(temporary_directory) if temporary_directory.exist?
  end

  def pull(input: StringIO.new("events_development\n"), **overrides)
    database_pull(input:, **overrides).call
  end

  def backup(**overrides)
    database_pull(**overrides).backup
  end

  def restore_backup(file, input: StringIO.new("events_development\n"), **overrides)
    database_pull(input:, **overrides).restore_backup(file)
  end

  def database_pull(input: StringIO.new, **overrides)
    described_class.new(
      database_config:,
      rails_environment: "development",
      backup_dir:,
      disconnect:,
      sanitizer:,
      env: environment,
      input:,
      output:,
      runner:,
      clock: class_double(Time, now: Time.utc(2026, 8, 21, 12)),
      process_id: 123,
      lock_directory: temporary_directory,
      nonce_generator: class_double(SecureRandom, hex: "a1b2c3d4"),
      **overrides
    )
  end

  def leftover_backup_files
    backup_dir.children.reject { |path| path.extname == ".gpg" }
  end

  it "creates, validates, and encrypts a timestamped production backup without changing either database" do
    filename = "easy-rsvp-production-20260821T120000Z.pgdump.gpg"
    remote_filename = "easy-rsvp-production-20260821T120000Z-123-a1b2c3d4.pgdump"
    partial = backup_dir.join(".#{filename}.partial")
    expected = backup_dir.join(filename)
    result = backup

    expect(result).to eq(expected)
    expect(File.binread(result)).to eq("encrypted")
    expect(File.stat(result).mode & 0o777).to eq(0o600)
    expect(backup_dir.children).to eq([ expected ])

    expect(runner.copied_dumps.length).to eq(1)
    plaintext = runner.copied_dumps.first
    expect(plaintext.dirname.basename.to_s).to start_with("easy-rsvp-plaintext-")
    expect(plaintext.dirname.dirname).to eq(backup_dir)

    commands = runner.calls.map { |call| call.fetch(:command) }
    expect(commands[0]).to eq([
      "gpg", "--batch", "--yes", "--auto-key-locate", "local", "--encrypt", "--recipient", "backups@example.test",
      "--output", File::NULL, "--", File::NULL
    ])
    expect(commands[1]).to eq([
      "ssh", "root@example.test",
      "umask 077 && dokku postgres:export easy-rsvp-db > /tmp/#{remote_filename}"
    ])
    expect(commands[2]).to eq([
      "scp", "--",
      "root@example.test:/tmp/#{remote_filename}",
      plaintext.to_s
    ])
    expect(commands[3]).to eq([
      "ssh", "-o", "ConnectTimeout=15", "root@example.test",
      "rm -f -- /tmp/#{remote_filename}"
    ])
    expect(commands[4]).to eq([
      postgres_bin.join("pg_restore").to_s,
      "--list",
      plaintext.to_s
    ])
    expect(commands[5]).to eq([
      postgres_bin.join("pg_restore").to_s,
      "--file=#{File::NULL}",
      plaintext.to_s
    ])
    expect(commands[6]).to eq([
      "gpg", "--batch", "--yes", "--encrypt", "--recipient", "backups@example.test",
      "--output", partial.to_s, "--", plaintext.to_s
    ])
    expect(runner.calls[4].fetch(:env)).to include("PGPASSWORD" => nil, "PGDATABASE" => nil)
    expect(runner.calls[5].fetch(:env)).to include("PGPASSWORD" => nil, "PGDATABASE" => nil)
    expect(commands.map { |command| File.basename(command.first) }).not_to include(
      "pg_dump", "dropdb", "createdb", "psql"
    )
    expect(disconnect).not_to have_received(:call)
  end

  it "requires a GPG recipient before contacting the server" do
    environment.delete("BACKUP_GPG_RECIPIENT")

    expect { backup }.to raise_error(described_class::Error, /Set BACKUP_GPG_RECIPIENT/)
    expect(runner.calls).to be_empty
  end

  it "requires the GPG recipient's public key before contacting the server" do
    runner.missing_gpg_key = true

    expect { backup }.to raise_error(described_class::Error, /BACKUP_GPG_RECIPIENT is not a usable encryption key/)
    expect(runner.calls.map { |call| call.fetch(:command).first }).to eq([ "gpg" ])
    expect(backup_dir).not_to exist
  end

  it "leaves no plaintext or partial file when encryption fails" do
    runner.fail_encryption = true

    expect { backup }.to raise_error(described_class::CommandError, /encryption broke/)
    expect(backup_dir.children).to be_empty
    expect(runner.calls.map { |call| call.fetch(:command) }).to include([
      "ssh", "-o", "ConnectTimeout=15", "root@example.test",
      "rm -f -- /tmp/easy-rsvp-production-20260821T120000Z-123-a1b2c3d4.pgdump"
    ])
  end

  it "leaves no plaintext or partial file when interrupted" do
    allow(runner).to receive(:run!).and_wrap_original do |original, *command, **options|
      raise Interrupt if command.first == "gpg" && command.include?("--encrypt") && command.last != File::NULL

      original.call(*command, **options)
    end

    expect { backup }.to raise_error(Interrupt)
    expect(backup_dir.children).to be_empty
  end

  it "does not publish an invalid production backup" do
    runner.small_production_dump = true

    expect { backup }.to raise_error(described_class::Error, /suspiciously small/)
    expect(backup_dir.children).to be_empty
  end

  it "fails and removes local files when the remote export cannot be removed" do
    runner.fail_remote_cleanup = true

    expect { backup }.to raise_error(described_class::Error, %r{remove production export /tmp/})
    expect(backup_dir.children).to be_empty
  end

  it "preserves a copy error when remote cleanup also fails" do
    runner.fail_copy = true
    runner.fail_remote_cleanup = true

    expect { backup }.to raise_error(described_class::CommandError, /copy broke/)
    expect(output.string).to match(%r{Warning: Could not remove production export /tmp/})
  end

  it "does not publish an archive that cannot be read completely" do
    runner.fail_archive_read = true

    expect { backup }.to raise_error(described_class::CommandError, /archive read broke/)
    expect(backup_dir.children).to be_empty
  end

  it "refuses to overwrite a backup from the same timestamp" do
    first = backup
    runner.calls.clear

    expect { backup }.to raise_error(described_class::Error, /existing backup/)
    expect(first.basename.to_s).to eq("easy-rsvp-production-20260821T120000Z.pgdump.gpg")
    expect(runner.calls.map { |call| call.fetch(:command).first }).to eq([ "gpg" ])
  end

  it "does not delete a partial file reserved by another backup" do
    FileUtils.mkdir_p(backup_dir)
    partial = backup_dir.join(".easy-rsvp-production-20260821T120000Z.pgdump.gpg.partial")
    File.binwrite(partial, "another backup is writing here")

    expect { backup }.to raise_error(described_class::Error, /Another backup/)
    expect(File.binread(partial)).to eq("another backup is writing here")
    expect(runner.calls.map { |call| call.fetch(:command).first }).to eq([ "gpg" ])
  end

  it "warns about a plaintext directory left by an interrupted run" do
    leftover = backup_dir.join("easy-rsvp-plaintext-20260820-1-abc")
    FileUtils.mkdir_p(leftover)
    old_export = backup_dir.join("easy-rsvp-production-20260820T120000Z-1.pgdump")
    FileUtils.touch(old_export)

    backup

    expect(output.string).to include("Warning: #{leftover} holds unencrypted production data")
    expect(output.string).to include("Warning: #{old_export} holds unencrypted production data")
  end

  describe "restoring an encrypted backup" do
    let(:encrypted_backup) { temporary_directory.join("easy-rsvp-production-20260820T120000Z.pgdump.gpg") }

    before { File.binwrite(encrypted_backup, "encrypted") }

    it "decrypts into a removed owner-only directory and replaces development after backing it up" do
      result = restore_backup(encrypted_backup)

      commands = runner.calls.map { |call| call.fetch(:command) }
      decrypt = commands.first
      plaintext = decrypt[decrypt.index("--output") + 1]
      expect(decrypt).to eq([ "gpg", "--decrypt", "--output", plaintext, "--", encrypted_backup.to_s ])
      expect(Pathname(plaintext).dirname.basename.to_s).to start_with("easy-rsvp-plaintext-")
      expect(commands).to include(a_collection_including("--dbname=events_development_import", plaintext))
      expect(commands.map { |command| File.basename(command.first) }).not_to include("ssh", "scp")
      expect(disconnect).to have_received(:call)
      expect(sanitizer).to have_received(:sanitize_import!).once
      expect(result).to eq(backup_dir.join("easy-rsvp-development-before-20260821T120000Z-123.pgdump"))
      expect(backup_dir.children).to eq([ result ])
    end

    it "leaves development alone and removes the plaintext when the restore fails" do
      runner.fail_production_restore = true

      expect { restore_backup(encrypted_backup) }.to raise_error(described_class::Error, /Restoring the production export failed/)
      expect(output.string).to include("events_development was not changed")
      expect(leftover_backup_files.map { |path| path.basename.to_s })
        .to eq([ "easy-rsvp-development-before-20260821T120000Z-123.pgdump" ])
    end

    it "does not run commands when confirmation is wrong" do
      expect { restore_backup(encrypted_backup, input: StringIO.new("no\n")) }
        .to raise_error(described_class::Error, /Aborted/)
      expect(runner.calls).to be_empty
    end

    it "reports a missing backup file" do
      expect { restore_backup(temporary_directory.join("missing.pgdump.gpg")) }
        .to raise_error(described_class::Error, /No backup found/)
      expect(runner.calls).to be_empty
    end
  end

  it "stages, copies, validates, and restores production after backing up development" do
    result = pull

    commands = runner.calls.map { |call| call.fetch(:command) }
    expect(commands[0]).to eq([
      "ssh", "root@example.test",
      "umask 077 && dokku postgres:export easy-rsvp-db > /tmp/easy-rsvp-production-20260821T120000Z-123.pgdump"
    ])
    expect(commands[1]).to eq([
      "scp", "--",
      "root@example.test:/tmp/easy-rsvp-production-20260821T120000Z-123.pgdump",
      runner.copied_dumps.first.to_s
    ])
    expect(commands[2]).to eq([
      "ssh", "-o", "ConnectTimeout=15", "root@example.test",
      "rm -f -- /tmp/easy-rsvp-production-20260821T120000Z-123.pgdump"
    ])
    expect(commands.map { |command| File.basename(command.first) }).to include(
      "pg_dump", "pg_restore", "dropdb", "createdb", "psql"
    )
    expect(disconnect).to have_received(:call)
    expect(sanitizer).to have_received(:sanitize_import!).once
    expect(backup_dir.children).to eq([ result ])
    expect(result.basename.to_s).to start_with("easy-rsvp-development-before-")
  end

  def commands = runner.calls.map { |call| [ File.basename(call.fetch(:command).first), *call.fetch(:command).drop(1) ] }

  ERASE = [
    "psql", "--no-psqlrc", "--quiet", "--set=ON_ERROR_STOP=1", "--dbname=events_development_import",
    "--command=VACUUM (FULL)", "--command=DELETE FROM pg_statistic", "--command=VACUUM (FULL, ANALYZE)"
  ].freeze

  it "gives the import the development name only once it is sanitized" do
    before_sanitizing = nil
    allow(sanitizer).to receive(:sanitize_import!) { before_sanitizing = commands.dup }

    pull

    drop_import = [ "dropdb", "--if-exists", "--force", "events_development_import" ]
    drop_previous = [ "dropdb", "--if-exists", "--force", "events_development_previous" ]
    expect(before_sanitizing.last(3)).to match([
      drop_import, [ "createdb", "events_development_import" ], a_collection_including("pg_restore", "--dbname=events_development_import")
    ])
    expect(commands.drop(before_sanitizing.size)).to eq([
      ERASE,
      drop_previous,
      [ "psql", "--no-psqlrc", "--quiet", "--set=ON_ERROR_STOP=1", "--single-transaction", "--dbname=postgres",
        "--command=ALTER DATABASE events_development RENAME TO events_development_previous",
        "--command=ALTER DATABASE events_development_import RENAME TO events_development" ],
      drop_previous
    ])
  end

  def fail_command(executable, *arguments)
    runner.on_command = lambda do |command|
      next unless File.basename(command.first) == executable && (arguments - command).empty?

      raise described_class::CommandError.new(command, "Key (name)=(Jane Doe)")
    end
  end

  # After any kind of failure: nothing replaced the development database, and
  # the import and the export are gone.
  def expect_development_untouched
    expect(commands.last).to eq([ "dropdb", "--if-exists", "--force", "events_development_import" ])
    expect(commands.select { |command| command.last == "events_development" }.map(&:first)).to eq([ "pg_dump" ])
    expect(output.string).to include("events_development was not changed")
    expect(output.string).not_to include("refreshed")
    expect(backup_dir.children.map { |path| path.basename.to_s }).to all(include("development-before"))
  end

  it "drops the import when sanitizing fails, without repeating the failing row" do
    allow(sanitizer).to receive(:sanitize_import!).and_raise(ArgumentError, "Key (name)=(Jane Doe)")

    expect { pull }.to raise_error(described_class::Error, "Sanitizing failed (ArgumentError).")
    expect(commands.map(&:first)).not_to include("psql")
    expect_development_untouched
  end

  it "says what the sanitizer refused" do
    allow(sanitizer).to receive(:sanitize_import!).and_raise(DevelopmentDataSanitizer::Error, "unknown column x.email")

    expect { pull }.to raise_error(described_class::Error, /unknown column x.email/)
    expect_development_untouched
  end

  # Harmless only while the pull ignores them.
  def signal_all = %w[HUP INT TERM].each { |signal| Process.kill(signal, Process.pid) }

  it "keeps the terminal's Ctrl-C from the commands that swap and drop databases" do
    pull

    grouped = runner.calls.select { |call| call.fetch(:own_group) }.map { |call| call.fetch(:command) }
    expect(grouped.map { |command| File.basename(command.first) }).to eq(%w[dropdb dropdb psql dropdb])
  end

  it "runs a command in its own process group when asked" do
    group = ->(**options) { described_class::CommandRunner.new.run!("sh", "-c", "test $(ps -o pgid= -p $$) = $$", **options) }

    expect(group.call(own_group: true)).to be(true)
    expect { group.call }.to raise_error(described_class::CommandError)
  end

  it "removes the remote export even when interrupted meanwhile" do
    runner.on_command = lambda do |command|
      signal_all if command.first == "ssh" && command.last.start_with?("rm -f")
    end

    expect { pull }.not_to raise_error
  end

  it "refuses a second pull at the same time" do
    allow(sanitizer).to receive(:sanitize_import!) do
      expect { pull }.to raise_error(described_class::Error, /Another pull is using events_development_import/)
    end

    expect { pull }.not_to raise_error
    expect(sanitizer).to have_received(:sanitize_import!).once
  end

  it "drops the import when interrupted, even if interrupted again meanwhile" do
    allow(sanitizer).to receive(:sanitize_import!) do
      runner.on_command = ->(command) { signal_all if command.last == "events_development_import" }
      raise Interrupt
    end
    handler = Signal.trap("INT", "DEFAULT")

    expect { pull }.to raise_error(Interrupt)
    expect_development_untouched
    expect(Signal.trap("INT", handler)).to eq("DEFAULT")
  end

  it "drops the import even when the terminal is gone" do
    allow(sanitizer).to receive(:sanitize_import!) do
      allow(output).to receive(:puts).and_raise(Errno::EIO)
      raise Interrupt
    end

    expect { pull }.to raise_error(Interrupt)
    expect(commands.last).to eq([ "dropdb", "--if-exists", "--force", "events_development_import" ])
  end

  it "says what to drop when the import cannot be dropped" do
    allow(sanitizer).to receive(:sanitize_import!) do
      fail_command("dropdb", "events_development_import")
      raise DevelopmentDataSanitizer::Error, "refused"
    end

    expect { pull }.to raise_error(described_class::Error, /refused/)
    expect(output.string).to include("Drop it: it may hold unsanitized production data")
    expect(output.string).not_to include("Jane Doe")
  end

  it "finishes the replacement when interrupted during it" do
    handler = Signal.trap("INT", "DEFAULT")
    allow(disconnect).to receive(:call) do
      runner.on_command = ->(_command) { signal_all }
    end

    pull

    expect(commands.last).to eq([ "dropdb", "--if-exists", "--force", "events_development_previous" ])
    expect(output.string).to include("refreshed")
    expect(output.string).not_to include("was not changed")
  ensure
    Signal.trap("INT", handler)
  end

  it "says what to drop when the drop command cannot even start" do
    allow(sanitizer).to receive(:sanitize_import!) do
      runner.on_command = ->(_command) { raise Errno::EAGAIN }
      raise DevelopmentDataSanitizer::Error, "refused"
    end

    expect { pull }.to raise_error(described_class::Error, /refused/)
    expect(output.string).to include("Drop it: it may hold unsanitized production data")
  end

  it "asks to close connections when the development database is in use" do
    fail_command("psql", "--single-transaction")

    expect { pull }.to raise_error(described_class::Error, /close everything connected to it/)
    expect_development_untouched
  end

  it "succeeds with a warning when the replaced database cannot be dropped" do
    runner.on_command = lambda do |command|
      fail_command("dropdb", "events_development_previous") if command.include?("--single-transaction")
    end

    expect { pull }.not_to raise_error
    expect(output.string).to include("Warning: could not drop events_development_previous").and include("refreshed")
  end

  it "does not contact production when the sanitizer refuses the local target" do
    allow(sanitizer).to receive(:validate_target!).and_raise(DevelopmentDataSanitizer::Error, "Unset PGHOST first.")

    expect { pull }.to raise_error(described_class::Error, /Unset PGHOST/)
    expect(runner.calls).to be_empty
  end

  it "does not run commands when confirmation is wrong" do
    expect { pull(input: StringIO.new("no\n")) }
      .to raise_error(described_class::Error, /Aborted/)
    expect(runner.calls).to be_empty
  end

  it "permits an exact noninteractive confirmation" do
    environment["CONFIRM_PULL_PRODUCTION"] = "events_development"

    expect { pull(input: StringIO.new) }.not_to raise_error
  end

  it "supports Rails database configs that expose connection settings through configuration_hash" do
    config = HashDatabaseConfig.new(
      adapter: "postgresql",
      database: "events_development",
      host: nil,
      configuration_hash: { port: 5432, username: "events", password: "secret" }
    )

    pull(database_config: config)

    postgres_call = runner.calls.find { |call| File.basename(call.fetch(:command).first) == "pg_dump" }
    expect(postgres_call.fetch(:env)).to include(
      "PGPORT" => "5432",
      "PGUSER" => "events",
      "PGPASSWORD" => "secret"
    )
  end

  it "refuses a non-development Rails environment" do
    expect { pull(rails_environment: "production") }
      .to raise_error(described_class::Error, /outside the development/)
    expect(runner.calls).to be_empty
  end

  it "refuses any database other than events_development" do
    config = database_config.with(database: "events_production")

    expect { pull(database_config: config) }
      .to raise_error(described_class::Error, /expected "events_development"/)
    expect(runner.calls).to be_empty
  end

  it "clears inherited PostgreSQL connection overrides for local commands" do
    pull

    postgres_calls = runner.calls.select do |call|
      described_class::POSTGRES_EXECUTABLES.include?(File.basename(call.fetch(:command).first))
    end
    expect(postgres_calls).not_to be_empty
    postgres_calls.each do |call|
      expect(call.fetch(:env)).to include(
        "PGHOST" => nil, "PGPORT" => nil, "PGUSER" => nil, "PGPASSWORD" => nil,
        "PGHOSTADDR" => nil, "PGSERVICE" => nil, "PGSERVICEFILE" => nil
      )
    end
  end

  it "uses the newest installed PostgreSQL tools when PG_BIN is not set" do
    installs = %w[postgresql@9.6 postgresql@14 postgresql@18].to_h do |name|
      directory = temporary_directory.join(name, "bin")
      FileUtils.mkdir_p(directory)
      described_class::POSTGRES_EXECUTABLES.each do |executable|
        FileUtils.touch(directory.join(executable))
        FileUtils.chmod(0o700, directory.join(executable))
      end
      [ name, directory.to_s ]
    end
    allow(Dir).to receive(:[]).and_call_original
    allow(Dir).to receive(:[]).with(*described_class::VERSIONED_POSTGRES_BINS).and_return(installs.values)
    environment.delete("PG_BIN")
    environment["PATH"] = installs.fetch("postgresql@14")

    backup

    pg_restore_calls = runner.calls.map { |call| call.fetch(:command).first }.grep(/pg_restore\z/)
    expect(pg_restore_calls).to all(eq(File.join(installs.fetch("postgresql@18"), "pg_restore")))
  end

  it "rejects SSH options in place of a hostname" do
    environment["DOKKU_HOST"] = "-V"

    expect { pull }.to raise_error(described_class::Error, /DOKKU_HOST/)
    expect(runner.calls).to be_empty
  end

  it "refuses a development configuration pointed at a remote host" do
    remote_config = database_config.with(host: "database.example.test")

    expect { pull(database_config: remote_config) }
      .to raise_error(described_class::Error, /non-local database host/)
    expect(runner.calls).to be_empty
  end

  [ nil, "", "   " ].each do |host|
    it "rejects a missing or blank Dokku host (#{host.inspect}) before running commands" do
      host.nil? ? environment.delete("DOKKU_HOST") : environment["DOKKU_HOST"] = host

      expect { pull }.to raise_error(described_class::Error, /Set DOKKU_HOST/)
      expect(runner.calls).to be_empty
      expect(disconnect).not_to have_received(:call)
      expect(backup_dir).not_to exist
    end
  end

  it "requires an explicit Dokku PostgreSQL service" do
    environment.delete("DOKKU_PG_SERVICE")

    expect { pull }.to raise_error(described_class::Error, /DOKKU_PG_SERVICE/)
    expect(runner.calls).to be_empty
  end

  it "does not touch development when the copied archive is invalid" do
    runner.small_production_dump = true

    expect { pull }.to raise_error(described_class::Error, /suspiciously small/)
    commands = runner.calls.map { |call| call.fetch(:command) }
    expect(commands.map { |command| File.basename(command.first) }).not_to include(
      "pg_dump", "dropdb", "createdb"
    )
    expect(commands).to include([
      "ssh", "-o", "ConnectTimeout=15", "root@example.test",
      "rm -f -- /tmp/easy-rsvp-production-20260821T120000Z-123.pgdump"
    ])
  end

  it "drops the import after a restore failure, without repeating the failing row" do
    runner.fail_production_restore = true

    expect { pull }.to raise_error(described_class::Error) { |error|
      expect(error.message).to start_with("Restoring the production export failed.")
      expect(error.message).not_to include("restore broke")
    }
    expect_development_untouched
  end
end
