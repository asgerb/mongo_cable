require "test_helper"

class MongoCable::MessageIndexesTest < ActiveSupport::TestCase
  Message = MongoCable::Message

  # Index experiments run in a throwaway database so they never touch the
  # indexes of the shared test collections.
  setup do
    @database = "mongo_cable_test_indexes_#{SecureRandom.hex(4)}"
  end

  teardown do
    Message.mongo_client.use(@database).database.drop
  end

  test "declares only the polling index and the TTL index" do
    specs = Message.index_specifications.map { |spec| [ spec.key, spec.options ] }

    assert_equal [
      [ { channel_hash: 1, _id: 1 }, {} ],
      [ { created_at: 1 }, { expire_after: 86400 } ]
    ], specs
  end

  test "index definitions include the TTL index using message_retention" do
    with_cable_config(message_retention: "2.hours") do
      assert_equal [
        [ { channel_hash: 1, _id: 1 }, {} ],
        [ { created_at: 1 }, { expire_after_seconds: 7200 } ]
      ], Message.index_definitions
    end
  end

  test "index definitions omit the TTL index when autotrim is disabled" do
    with_cable_config(autotrim: false) do
      assert_equal [ [ { channel_hash: 1, _id: 1 }, {} ] ], Message.index_definitions
    end
  end

  test "sync_indexes creates the indexes on a missing collection" do
    with_cable_config(message_retention: "1.hour") do
      in_scratch_database do
        changes = Message.sync_indexes

        assert_equal 2, changes.size
        assert_equal({ "channel_hash_1__id_1" => nil, "created_at_1" => 3600 }, index_summary)
        assert_empty Message.index_problems
        assert_empty Message.sync_indexes, "second sync should be a no-op"
      end
    end
  end

  test "sync_indexes updates expireAfterSeconds when message_retention changes" do
    in_scratch_database do
      with_cable_config(message_retention: "1.hour") { Message.sync_indexes }

      with_cable_config(message_retention: "2.hours") do
        assert_equal [ "TTL index created_at_1 has expireAfterSeconds 3600, expected 7200" ], Message.index_problems

        # Plain index creation is rejected by MongoDB in this situation.
        error = assert_raises(Mongo::Error::OperationFailure) do
          Message.collection.indexes.create_one({ created_at: 1 }, expire_after: 7200)
        end
        assert_equal 85, error.code # IndexOptionsConflict

        changes = Message.sync_indexes

        assert_equal [ "Changed expireAfterSeconds on created_at_1 from 3600 to 7200" ], changes
        assert_equal 7200, index_summary["created_at_1"]
        assert_empty Message.index_problems
      end
    end
  end

  test "sync_indexes drops the TTL index when autotrim is disabled" do
    in_scratch_database do
      with_cable_config(message_retention: "1.hour") { Message.sync_indexes }

      with_cable_config(autotrim: false) do
        assert_equal [ "TTL index created_at_1 still exists but autotrim is disabled" ], Message.index_problems

        changes = Message.sync_indexes

        assert_equal [ "Dropped TTL index created_at_1 (autotrim is disabled)" ], changes
        assert_equal({ "channel_hash_1__id_1" => nil }, index_summary)
        assert_empty Message.index_problems
      end
    end
  end

  test "sync_indexes recreates a non-TTL created_at index as a TTL index" do
    in_scratch_database do
      Message.collection.indexes.create_one({ created_at: 1 })

      with_cable_config(message_retention: "1.hour") do
        Message.sync_indexes

        assert_equal 3600, index_summary["created_at_1"]
      end
    end
  end

  test "sync_indexes drops indexes declared by earlier versions" do
    in_scratch_database do
      Message::LEGACY_INDEX_KEYS.each { |key| Message.collection.indexes.create_one(key) }

      with_cable_config do
        changes = Message.sync_indexes

        assert_includes changes, "Dropped unused index channel_1"
        assert_includes changes, "Dropped unused index channel_hash_1"
        assert_includes changes, "Dropped unused index channel_hash_1_created_at_1"
        assert_equal({ "channel_hash_1__id_1" => nil, "created_at_1" => 86400 }, index_summary)
      end
    end
  end

  test "index_problems reports missing indexes" do
    in_scratch_database do
      with_cable_config do
        assert_equal [
          'missing index {"channel_hash":1,"_id":1}',
          'missing index {"created_at":1}'
        ], Message.index_problems
      end
    end
  end

  test "check_indexes logs a warning with the command to run" do
    log = StringIO.new
    in_scratch_database do
      with_logger(Logger.new(log)) { Message.check_indexes }
    end

    assert_match(/missing index/, log.string)
    assert_match(/bin\/rails mongo_cable:sync_indexes/, log.string)
  end

  test "check_indexes does not raise when the database is unavailable" do
    with_stubbed(Message, :index_problems, -> { raise Mongo::Error::NoServerAvailable.new(Mongo::ServerSelector.primary) }) do
      assert_nothing_raised { Message.check_indexes }
    end
  end

  test "check_indexes_once only checks once per process" do
    calls = Concurrent::AtomicFixnum.new
    original = Message.instance_variable_get(:@index_check_pending)
    Message.instance_variable_set(:@index_check_pending, Concurrent::AtomicBoolean.new(true))

    with_stubbed(Message, :check_indexes, -> { calls.increment }) do
      threads = 3.times.map { Message.check_indexes_once }.compact
      threads.each(&:join)
    end

    assert_equal 1, calls.value
  ensure
    Message.instance_variable_set(:@index_check_pending, original)
  end

  private
    # Sets the app-wide cable config through the path MongoCable reads it
    # from, resetting its memo on both sides.
    def with_cable_config(**config)
      server_config = ActionCable.server.config
      original = server_config.cable
      server_config.cable = { adapter: "mongo_cable" }.merge(config).with_indifferent_access
      MongoCable.reset_config!
      yield
    ensure
      server_config.cable = original
      MongoCable.reset_config!
    end

    def in_scratch_database(&block)
      Message.with(database: @database) { block.call }
    end

    def index_summary
      Message.collection.indexes.reject { |index| index["name"] == "_id_" }
        .to_h { |index| [ index["name"], index["expireAfterSeconds"] ] }
    end

    def with_logger(logger)
      with_stubbed(Rails, :logger, logger) { yield }
    end
end
