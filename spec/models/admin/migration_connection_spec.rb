# frozen_string_literal: true

# Verify inline migration tracking, advisory lock cleanup, timeout lock diagnostics, migration worker cleanup after
# failures and timeouts, and that migrations run in production without touching the tmp debug log (which is not
# writable there).
require 'rails_helper'

RSpec.describe Admin::MigrationConnection, type: :model do
  describe '.migrate' do
    it 'runs inline when the current connection is pinned' do
      connection_pool = ActiveRecord::Base.connection_pool
      expect(connection_pool.with_connection(&:pinned)).to be(true)

      calling_thread = Thread.current
      expect(described_class).to receive(:call_migration_context).with('test_migrations') do
        expect(Thread.current).to eq(calling_thread)
      end

      expect(described_class.migrate('test_migrations')).to be(true)
    end

    it 'records pending files from a migration run on the pinned connection' do
      migration_directory = Dir.mktmpdir('inline_migration')
      migration_seconds = SecureRandom.random_number(86_400)
      migration_version = format('20000101%02d%02d%02d', migration_seconds / 3600,
                                 migration_seconds / 60 % 60, migration_seconds % 60)
      migration_suffix = SecureRandom.hex(6)
      migration_class = "InlineProbe#{migration_suffix.camelize}"
      migration_file = File.join(migration_directory, "#{migration_version}_inline_probe_#{migration_suffix}.rb")
      expanded_migration_file = File.expand_path(migration_file)
      table_name = "dynamic_test.inline_probe_#{migration_suffix}"

      File.write migration_file, <<~RUBY
        class #{migration_class} < ActiveRecord::Migration[8.1]
          def change
            create_table '#{table_name}' do |t|
              t.string :value
            end
          end
        end
      RUBY

      expect(ActiveRecord::Base.connection_pool.with_connection(&:pinned)).to be(true)
      described_class.migrate(migration_directory)

      expect(described_class.inline_migration_files).to include(expanded_migration_file)
      expect(ActiveRecord::Base.connection.data_source_exists?(table_name)).to be(true)
      expect(described_class.take_inline_migration_files!).to eq([expanded_migration_file])
      expect(described_class.inline_migration_files).to be_empty
    ensure
      described_class.take_inline_migration_files!
      described_class.reset_inline_migration_flag!
      FileUtils.remove_entry(migration_directory) if migration_directory && File.exist?(migration_directory)
    end

    it 'records only migrations completed before an inline migration failure' do
      migration_directory = Dir.mktmpdir('inline_migration_failure')
      migration_suffix = SecureRandom.hex(6)
      first_version = format('20000101%06d', SecureRandom.random_number(86_400))
      second_version = format('20000102%06d', SecureRandom.random_number(86_400))
      first_class = "InlineSuccess#{migration_suffix.camelize}"
      second_class = "InlineFailure#{migration_suffix.camelize}"
      table_name = "dynamic_test.inline_probe_#{migration_suffix}"
      first_file = File.join(migration_directory, "#{first_version}_inline_success_#{migration_suffix}.rb")
      second_file = File.join(migration_directory, "#{second_version}_inline_failure_#{migration_suffix}.rb")
      expanded_first_file = File.expand_path(first_file)
      failed_file = Rails.root.join(described_class.db_migration_failed_dirname, File.basename(second_file))

      File.write first_file, <<~RUBY
        class #{first_class} < ActiveRecord::Migration[8.1]
          def change
            create_table '#{table_name}' do |t|
              t.string :value
            end
          end
        end
      RUBY
      File.write second_file, <<~RUBY
        class #{second_class} < ActiveRecord::Migration[8.1]
          def change
            raise 'inline migration failure'
          end
        end
      RUBY

      expect(ActiveRecord::Base.connection_pool.with_connection(&:pinned)).to be(true)
      expect do
        described_class.migrate(migration_directory, do_migration: second_file)
      end.to raise_error(FphsException, /inline migration failure/)

      expect(described_class.inline_migration_files).to eq([expanded_first_file])
      expect(ActiveRecord::Base.connection.data_source_exists?(table_name)).to be(true)
    ensure
      described_class.take_inline_migration_files!
      described_class.reset_inline_migration_flag!
      FileUtils.rm_f failed_file if failed_file
      FileUtils.remove_entry(migration_directory) if migration_directory && File.exist?(migration_directory)
    end

    it 'releases the advisory lock after a failing inline migration so another connection can migrate' do
      failed_directory = Dir.mktmpdir('inline_migration_sql_failure')
      next_directory = Dir.mktmpdir('separate_connection_migration')
      suffix = SecureRandom.hex(6)
      failed_version = format('20000103%06d', SecureRandom.random_number(86_400))
      next_version = format('20000104%06d', SecureRandom.random_number(86_400))
      failed_class = "InlineSqlFailure#{suffix.camelize}"
      next_class = "SeparateConnectionMigration#{suffix.camelize}"
      table_name = "dynamic_test.separate_connection_probe_#{suffix}"
      failed_file = File.join(failed_directory, "#{failed_version}_inline_sql_failure_#{suffix}.rb")
      next_file = File.join(next_directory, "#{next_version}_separate_connection_migration_#{suffix}.rb")
      moved_failed_file = Rails.root.join(described_class.db_migration_failed_dirname, File.basename(failed_file))

      File.write failed_file, <<~RUBY
        class #{failed_class} < ActiveRecord::Migration[8.1]
          def change
            execute "SELECT 1 / 0"
          end
        end
      RUBY
      File.write next_file, <<~RUBY
        class #{next_class} < ActiveRecord::Migration[8.1]
          def change
            self.class.const_set(:MIGRATION_BACKEND_PID, connection.select_value('SELECT pg_backend_pid()').to_i)
            create_table "#{table_name}" do |t|
              t.string :value
            end
          end
        end
      RUBY

      expect(ActiveRecord::Base.connection_pool.with_connection(&:pinned)).to be(true)
      expect do
        ActiveRecord::Base.transaction(requires_new: true) do
          described_class.migrate(failed_directory, do_migration: failed_file)
        end
      end.to raise_error(FphsException, /division by zero/i)

      connection = ActiveRecord::Base.connection
      pinned_backend_pid = connection.select_value('SELECT pg_backend_pid()').to_i
      expect(connection.select_value(
        'SELECT count(*) FROM pg_locks WHERE locktype = $tag$advisory$tag$ AND pid = pg_backend_pid()'
      ).to_i).to eq(0)

      migration_connection_class_name = "MigrationProbe#{suffix.camelize}"
      migration_connection_class = Object.const_set(
        migration_connection_class_name, Class.new(described_class)
      )
      migration_connection_class.abstract_class = true
      migration_connection_class.establish_connection(ActiveRecord::Base.connection_db_config)
      migration_connection_pool = migration_connection_class.connection_pool
      allow(ActiveRecord::Tasks::DatabaseTasks).to receive(:migration_connection_pool)
        .and_return(migration_connection_pool)
      allow(ActiveRecord::Tasks::DatabaseTasks).to receive(:migration_connection) do
        migration_connection_class.connection
      end

      connection_pool = ActiveRecord::Base.connection_pool
      calling_thread = Thread.current
      unpinned_connection_checked = false
      allow(connection_pool).to receive(:with_connection).and_wrap_original do |original, *args, &block|
        if Thread.current == calling_thread && !unpinned_connection_checked
          unpinned_connection_checked = true
          block.call(double(pinned: false))
        else
          original.call(*args, &block)
        end
      end

      expect(described_class.migrate(next_directory)).to be(true)
      expect(unpinned_connection_checked).to be(true)
      expect(Object.const_get(next_class).const_get(:MIGRATION_BACKEND_PID)).not_to eq(pinned_backend_pid)
      expect(migration_connection_class.connection.data_source_exists?(table_name)).to be(true)
    ensure
      described_class.take_inline_migration_files!
      described_class.reset_inline_migration_flag!
      if migration_connection_pool && table_name
        migration_connection_pool.with_connection do |other_connection|
          other_connection.drop_table(table_name, if_exists: true)
        end
        ActiveRecord::SchemaMigration.new(migration_connection_pool).delete_version(next_version)
      end
      migration_connection_pool&.disconnect!
      FileUtils.rm_f moved_failed_file if moved_failed_file
      if migration_connection_class_name && Object.const_defined?(migration_connection_class_name, false)
        Object.send(:remove_const, migration_connection_class_name)
      end
      Object.send(:remove_const, failed_class) if failed_class && Object.const_defined?(failed_class, false)
      Object.send(:remove_const, next_class) if next_class && Object.const_defined?(next_class, false)
      FileUtils.remove_entry(failed_directory) if failed_directory && File.exist?(failed_directory)
      FileUtils.remove_entry(next_directory) if next_directory && File.exist?(next_directory)
    end

    it 'stops the worker and raises a wrapped timeout when the connection is not pinned' do
      connection_pool = ActiveRecord::Base.connection_pool
      allow(connection_pool).to receive(:with_connection).and_yield(double(pinned: false))
      allow(described_class).to receive(:call_migration_context) { sleep 0.2 }
      stub_const('Settings::MigrationTimeoutSec', 0.01)

      worker_threads = []
      allow(Thread).to receive(:new).and_wrap_original do |new_thread, *args, &block|
        thread = new_thread.call(*args, &block)
        worker_threads << thread
        thread
      end

      expect { described_class.migrate('test_migrations') }
        .to raise_error(FphsException, /Migration did not complete within 0\.01 seconds/)
      expect(worker_threads).to all(satisfy { |thread| !thread.alive? })
    ensure
      worker_threads&.each do |thread|
        thread.kill
        thread.join
      end
    end

    it 'describes the caller transaction lock a blocked migration is waiting on' do
      main_connection = ActiveRecord::Base.connection
      main_connection.execute('LOCK TABLE ar_internal_metadata IN ACCESS EXCLUSIVE MODE')

      config = ActiveRecord::Base.connection_db_config.configuration_hash
      waiter = PG.connect(
        dbname: config[:database], host: config[:host], port: config[:port],
        user: config[:username], password: config[:password]
      )
      waiter.exec("SET search_path TO #{main_connection.schema_search_path}")
      waiting_thread = Thread.new do
        waiter.exec('SELECT 1 FROM ar_internal_metadata')
      rescue PG::Error
        nil
      end

      Timeout.timeout(5) do
        sleep 0.05 until main_connection.select_value(
          "SELECT count(*) FROM pg_stat_activity WHERE wait_event_type = 'Lock' AND datname = current_database()"
        ).to_i.positive?
      end

      diagnostics = described_class.lock_diagnostics
      caller_pid = main_connection.select_value('SELECT pg_backend_pid()')
      expect(diagnostics).to include("pid #{waiter.backend_pid} waiting on Lock/relation")
      expect(diagnostics).to include("blocked by caller pid #{caller_pid} (state")
      expect(diagnostics).to include('holds AccessExclusiveLock on ar_internal_metadata')
    ensure
      main_connection&.execute(
        "SELECT pg_cancel_backend(pid) FROM pg_stat_activity WHERE wait_event_type = 'Lock' AND datname = current_database() AND pid <> pg_backend_pid()"
      )
      waiting_thread&.join(5)
      waiter&.close
    end

    it 'wraps migration errors once and moves the failed migration file' do
      migration_directory = Dir.mktmpdir
      migration_file = File.join(migration_directory, "migration_failure_#{SecureRandom.hex}.rb")
      failed_file = Rails.root.join(described_class.db_migration_failed_dirname, File.basename(migration_file))
      File.write(migration_file, '# migration fixture')

      connection_pool = ActiveRecord::Base.connection_pool
      allow(connection_pool).to receive(:with_connection).and_yield(double(pinned: false))
      allow(described_class).to receive(:call_migration_context).and_raise(StandardError, 'migration exploded')
      expect(described_class).to receive(:move_failed_migration_file).once.and_call_original

      expect do
        described_class.migrate('test_migrations', do_migration: migration_file.to_s)
      end.to raise_error(FphsException) { |error|
        expect(error.message).to include('migration exploded')
        expect(error.message.scan('Failed migration').length).to eq(1)
      }

      expect(File).not_to exist(migration_file)
      expect(File).to exist(failed_file)
    ensure
      FileUtils.rm_f(failed_file) if failed_file
      FileUtils.remove_entry(migration_directory) if migration_directory && File.exist?(migration_directory)
    end

    it 'wraps syntax errors once and moves the failed migration file' do
      migration_directory = Dir.mktmpdir
      migration_file = File.join(migration_directory, "migration_syntax_failure_#{SecureRandom.hex}.rb")
      failed_file = Rails.root.join(described_class.db_migration_failed_dirname, File.basename(migration_file))
      File.write(migration_file, '# migration fixture')

      connection_pool = ActiveRecord::Base.connection_pool
      allow(connection_pool).to receive(:with_connection).and_yield(double(pinned: false))
      allow(described_class).to receive(:call_migration_context).and_raise(SyntaxError, 'migration syntax exploded')
      expect(described_class).to receive(:move_failed_migration_file).once.and_call_original

      expect do
        described_class.migrate('test_migrations', do_migration: migration_file)
      end.to raise_error(FphsException) { |error|
        expect(error.message).to include('migration syntax exploded')
        expect(error.message.scan('Failed migration').length).to eq(1)
      }

      expect(File).not_to exist(migration_file)
      expect(File).to exist(failed_file)
    ensure
      FileUtils.rm_f(failed_file) if failed_file
      FileUtils.remove_entry(migration_directory) if migration_directory && File.exist?(migration_directory)
    end
  end

  describe '.call_migration_context' do
    let(:migration_context) { double(migrate: true) }

    before do
      allow(described_class).to receive(:migration_context).and_return(migration_context)
    end

    it 'runs migrations in production without writing to the tmp debug log' do
      allow(Rails).to receive(:env).and_return(ActiveSupport::StringInquirer.new('production'))
      expect(File).not_to receive(:write)

      expect(described_class.call_migration_context('test_migrations')).to be(true)
      expect(migration_context).to have_received(:migrate)
    end

    it 'reports migration progress to the debug log helper outside production' do
      expect(ExceptionExtensions).to receive(:puts_or_tmp_log).with('Entering connection pool')
      expect(ExceptionExtensions).to receive(:puts_or_tmp_log).with(/Migration context/)

      described_class.call_migration_context('test_migrations')
      expect(migration_context).to have_received(:migrate)
    end
  end
end
