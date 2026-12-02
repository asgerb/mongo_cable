require "test_helper"
require "concurrent"

require "active_support/core_ext/hash/indifferent_access"
require "pathname"

class ActionCable::SubscriptionAdapter::MongoCableTest < ActionCable::TestCase
  WAIT_WHEN_EXPECTING_EVENT = 1
  WAIT_WHEN_NOT_EXPECTING_EVENT = 0.2

  setup do
    # Use a dedicated Configuration: ActionCable::Server::Base.new without
    # one shares (and would mutate) the global ActionCable.server config.
    @server = server = ActionCable::Server::Base.new(config: ActionCable::Server::Configuration.new)
    server.config.cable = cable_config.with_indifferent_access
    server.config.logger = Logger.new(StringIO.new).tap do |l|
      l.level = Logger::UNKNOWN
    end

    delete_messages

    # One adapter both sends and receives.
    @rx_adapter = @tx_adapter = server.config.pubsub_adapter.new(server)
  end

  teardown do
    @rx_adapter&.shutdown
    delete_messages
  end

  test "listener uses the polling interval from the server's cable config" do
    assert_equal 0.01, @rx_adapter.send(:listener).polling_interval
    # The app-level config (test/dummy/config/cable.yml) is not used.
    assert_equal 0.1, MongoCable.polling_interval
  end

  test "subscribe_and_unsubscribe" do
    subscribe_as_queue("channel") do |queue|
    end
  end

  test "basic_broadcast" do
    subscribe_as_queue("channel") do |queue|
      @tx_adapter.broadcast("channel", "hello world")

      assert_equal "hello world", next_message_in_queue(queue)
    end
  end

  test "broadcast_after_unsubscribe" do
    keep_queue = nil
    subscribe_as_queue("channel") do |queue|
      keep_queue = queue

      @tx_adapter.broadcast("channel", "hello world")

      assert_equal "hello world", next_message_in_queue(queue)
    end

    @tx_adapter.broadcast("channel", "hello void")

    sleep WAIT_WHEN_NOT_EXPECTING_EVENT
    assert_empty keep_queue
  end

  test "multiple_broadcast" do
    subscribe_as_queue("channel") do |queue|
      @tx_adapter.broadcast("channel", "bananas")
      @tx_adapter.broadcast("channel", "apples")

      received = []
      2.times { received << next_message_in_queue(queue) }
      assert_equal %w(apples bananas), received.sort
    end
  end

  test "identical_subscriptions" do
    subscribe_as_queue("channel") do |queue|
      subscribe_as_queue("channel") do |queue_2|
        @tx_adapter.broadcast("channel", "hello")

        assert_equal "hello", next_message_in_queue(queue_2)
      end

      assert_equal "hello", next_message_in_queue(queue)
    end
  end

  test "simultaneous_subscriptions" do
    subscribe_as_queue("channel") do |queue|
      subscribe_as_queue("other channel") do |queue_2|
        @tx_adapter.broadcast("channel", "apples")
        @tx_adapter.broadcast("other channel", "oranges")

        assert_equal "apples", next_message_in_queue(queue)
        assert_equal "oranges", next_message_in_queue(queue_2)
      end
    end
  end

  test "channel_filtered_broadcast" do
    subscribe_as_queue("channel") do |queue|
      @tx_adapter.broadcast("other channel", "one")
      @tx_adapter.broadcast("channel", "two")

      assert_equal "two", next_message_in_queue(queue)
    end
  end

  test "long_identifiers" do
    channel_1 = "#{'a' * 100}1"
    channel_2 = "#{'a' * 100}2"
    subscribe_as_queue(channel_1) do |queue|
      subscribe_as_queue(channel_2) do |queue_2|
        @tx_adapter.broadcast(channel_1, "apples")
        @tx_adapter.broadcast(channel_2, "oranges")

        assert_equal "apples", next_message_in_queue(queue)
        assert_equal "oranges", next_message_in_queue(queue_2)
      end
    end
  end

  test "does not send old messages" do
    @tx_adapter.broadcast("channel", "channel1")
    @tx_adapter.broadcast("channel", "channel2")

    subscribe_as_queue("channel") do |queue|
      assert_empty queue

      @tx_adapter.broadcast("channel", "channel3")
      @tx_adapter.broadcast("channel", "channel4")
      @tx_adapter.broadcast("other", "other1")
      @tx_adapter.broadcast("other", "other2")

      subscribe_as_queue("other") do |other_queue|
        assert_empty other_queue
      end
      assert_equal "channel3", next_message_in_queue(queue)
      assert_equal "channel4", next_message_in_queue(queue)
    end

    @tx_adapter.broadcast("channel", "channel5")
    @tx_adapter.broadcast("channel", "channel6")

    subscribe_as_queue("channel") do |queue|
      assert_empty queue
    end
  end

  # ObjectIds are generated client side: within one second, ids from different
  # processes sort by their random bytes, not by insertion order.
  test "delivers a later message whose id sorts lower than one already delivered" do
    channel = unique_channel
    now = Time.now

    subscribe_as_queue(channel) do |queue|
      insert_message(channel, "high", object_id_at(now, random: "ff"))
      assert_equal "high", next_message_in_queue(queue)

      insert_message(channel, "low", object_id_at(now, random: "00"))
      assert_equal "low", next_message_in_queue(queue)

      # A host whose clock runs a couple of seconds behind.
      insert_message(channel, "skewed", object_id_at(now - 2, random: "00"))
      assert_equal "skewed", next_message_in_queue(queue)

      sleep WAIT_WHEN_NOT_EXPECTING_EVENT
      assert_empty queue
    end
  end

  test "delivers messages inserted after subscribing even if their ids sort lower than older messages" do
    channel = unique_channel
    now = Time.now

    insert_message(channel, "old", object_id_at(now, random: "ff"))

    subscribe_as_queue(channel) do |queue|
      insert_message(channel, "new", object_id_at(now, random: "00"))
      assert_equal "new", next_message_in_queue(queue)
    end
  end

  test "does not deliver old messages whose ids sort higher than the newest message" do
    channel = unique_channel
    now = Time.now

    insert_message(channel, "old", object_id_at(now, random: "00"))
    insert_message(channel, "old future", object_id_at(now + 2, random: "ff"))

    subscribe_as_queue(channel) do |queue|
      assert_empty queue
    end
  end

  test "keeps delivering messages after polling errors" do
    log = StringIO.new
    @server.config.logger = Logger.new(log)
    listener = @rx_adapter.send(:listener)

    subscribe_as_queue(channel) do |queue|
      failures = fail_polls(listener, times: 3)
      Timeout.timeout(5) { Thread.pass until failures.value >= 1 }

      @tx_adapter.broadcast(channel, "hello after errors")

      assert_equal "hello after errors", next_message_in_queue(queue)
      assert_equal 3, failures.value
    end

    assert listener.send(:thread).alive?
    assert_equal 3, log.string.scan("Listener failed to poll for messages").size
    assert_includes log.string, "RuntimeError: injected polling error"
    assert_includes log.string, "Listener resumed polling after 3 consecutive failures"
  end

  test "shutdown interrupts the listener while it is backing off after errors" do
    listener = @rx_adapter.send(:listener)
    failures = fail_polls(listener, times: Float::INFINITY)
    listener.singleton_class.prepend(Module.new { def retry_delay(*) = 60 })

    Timeout.timeout(5) { Thread.pass until failures.value >= 1 }
    sleep 0.1 # let the thread enter its backoff sleep

    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    Timeout.timeout(5, nil, "shutdown hung") { @rx_adapter.shutdown }

    assert_operator Process.clock_gettime(Process::CLOCK_MONOTONIC) - started, :<, 1
    assert_not listener.send(:thread).alive?
  end

  test "polls with a Mongoid logger that does not support silence" do
    with_mongo_loggers(Logger.new(StringIO.new)) do
      assert_not_respond_to Mongoid.logger, :silence

      subscribe_as_queue(channel) do |queue|
        @tx_adapter.broadcast(channel, "hello plain logger")

        assert_equal "hello plain logger", next_message_in_queue(queue)
      end
    end
  end

  test "polls once per iteration with a multi-sink broadcast logger" do
    sinks = [ ActiveSupport::Logger.new(StringIO.new), ActiveSupport::Logger.new(StringIO.new) ]
    sinks.each { |sink| sink.level = Logger::DEBUG }

    with_mongo_loggers(ActiveSupport::BroadcastLogger.new(*sinks)) do
      listener = @rx_adapter.send(:listener)
      polls_per_iteration = Concurrent::Array.new
      levels_while_polling = Concurrent::Array.new
      listener.singleton_class.prepend(Module.new do
        define_method(:with_polling_volume) do |&block|
          polls = 0
          super() do
            polls += 1
            levels_while_polling << Mongoid.logger.level
            block.call
          end
        ensure
          polls_per_iteration << polls
        end
      end)

      subscribe_as_queue(channel) do |queue|
        @tx_adapter.broadcast(channel, "hello broadcast logger")

        assert_equal "hello broadcast logger", next_message_in_queue(queue)
      end

      assert_not_empty polls_per_iteration
      assert_equal [ 1 ], polls_per_iteration.uniq
      assert_equal [ Logger::ERROR ], levels_while_polling.uniq
    end
  end

  private
    def unique_channel
      "ordering-#{SecureRandom.hex(8)}"
    end

    # 4-byte timestamp | 5-byte "random" | 3-byte counter, with the random
    # bytes chosen so ids from the same second sort in a known order.
    def object_id_at(time, random:)
      @object_id_counter = (@object_id_counter || 0) + 1
      BSON::ObjectId.from_string(
        format("%08x%s%06x", time.to_i, random * 5, @object_id_counter)
      )
    end

    def insert_message(channel, payload, id)
      MongoCable::Message.collection.insert_one(
        _id: id,
        channel:,
        payload:,
        channel_hash: MongoCable::Message.channel_hash_for(channel),
        created_at: Time.current
      )
    end

    # A channel name unique to this test, so concurrent broadcasts to shared
    # names like "channel" can't leak into its queue.
    def channel
      @channel ||= "channel-#{SecureRandom.hex(8)}"
    end

    # Makes the next +times+ polls of +listener+ raise. Returns a counter of
    # the errors raised so far.
    def fail_polls(listener, times:)
      raised = Concurrent::AtomicFixnum.new

      listener.singleton_class.prepend(Module.new do
        define_method(:broadcast_messages) do
          if raised.value < times
            raised.increment
            raise "injected polling error"
          end
          super()
        end
      end)

      raised
    end

    def with_mongo_loggers(logger)
      old_mongoid_logger, old_mongo_logger = Mongoid.logger, Mongo::Logger.logger
      Mongoid.logger = Mongo::Logger.logger = logger
      yield
    ensure
      Mongoid.logger = old_mongoid_logger
      Mongo::Logger.logger = old_mongo_logger
    end

    def cable_config
      { adapter: "mongo_cable", message_retention: "1.second",
        polling_interval: "0.01.seconds" }
    end

    def subscribe_as_queue(channel, adapter = @rx_adapter)
      queue = Queue.new

      callback = ->(data) { queue << data }
      subscribed = Concurrent::Event.new
      adapter.subscribe(channel, callback, proc { subscribed.set })
      subscribed.wait(WAIT_WHEN_EXPECTING_EVENT)
      assert_predicate subscribed, :set?

      yield queue

      sleep WAIT_WHEN_NOT_EXPECTING_EVENT
      assert_empty queue
    ensure
      adapter.unsubscribe(channel, callback) if subscribed.set?
    end

    def delete_messages
      MongoCable::Message.delete_all
    end

    def next_message_in_queue(queue)
      Timeout.timeout(5, nil, "Failed to get next item in queue") { queue.pop }
    end
end
