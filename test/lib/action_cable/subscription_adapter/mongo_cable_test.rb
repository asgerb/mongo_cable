require "test_helper"
require "concurrent"

require "active_support/core_ext/hash/indifferent_access"
require "pathname"

class ActionCable::SubscriptionAdapter::MongoCableTest < ActionCable::TestCase
  WAIT_WHEN_EXPECTING_EVENT = 1
  WAIT_WHEN_NOT_EXPECTING_EVENT = 0.2

  setup do
    server = ActionCable::Server::Base.new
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
