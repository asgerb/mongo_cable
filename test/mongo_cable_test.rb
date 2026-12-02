require "test_helper"

class MongoCableTest < ActiveSupport::TestCase
  teardown do
    MongoCable.reset_config!
  end

  test "it has a version number" do
    assert MongoCable::VERSION
  end

  test "message ttl defaults to 1 day" do
    assert_equal 86400, MongoCable.message_ttl_seconds
  end

  test "message ttl custom duration" do
    with_cable_config(message_retention: "2.hours") do
      assert_equal 7200, MongoCable.message_ttl_seconds
    end
  end

  test "message ttl accepts plain numbers as seconds" do
    with_cable_config(message_retention: 3600) do
      assert_equal 3600, MongoCable.message_ttl_seconds
    end

    with_cable_config(message_retention: 90.5) do
      assert_equal 90, MongoCable.message_ttl_seconds
    end

    with_cable_config(message_retention: "3600") do
      assert_equal 3600, MongoCable.message_ttl_seconds
    end
  end

  test "message ttl accepts ActiveSupport::Duration" do
    with_cable_config(message_retention: 2.days) do
      assert_equal 172800, MongoCable.message_ttl_seconds
    end
  end

  test "message ttl accepts singular and plural units, with dot or space" do
    {
      "1.day" => 86400, "1.second" => 1, "30.minutes" => 1800,
      "1.week" => 604800, "2 hours" => 7200, "1 day" => 86400
    }.each do |value, expected|
      with_cable_config(message_retention: value) do
        assert_equal expected, MongoCable.message_ttl_seconds, value
      end
    end
  end

  test "unparseable durations fall back to the default with a warning" do
    [ "1.fortnight", "1.day.ago", "foo", "1.to_s", "instance_eval", -5, [] ].each do |value|
      with_cable_config(message_retention: value, polling_interval: value) do
        logs = capture_logs do
          assert_equal 86400, MongoCable.message_ttl_seconds, value.inspect
          assert_equal 0.1, MongoCable.polling_interval, value.inspect
        end

        assert_match(/Could not parse message_retention/, logs)
        assert_match(/Could not parse polling_interval/, logs)
      end
    end
  end

  test "blank durations use the default without warning" do
    with_cable_config(message_retention: "", polling_interval: nil) do
      logs = capture_logs do
        assert_equal 86400, MongoCable.message_ttl_seconds
        assert_equal 0.1, MongoCable.polling_interval
      end

      assert_empty logs
    end
  end

  test "polling interval defaults to 0.1" do
    assert_equal 0.1, MongoCable.polling_interval
  end

  test "polling interval custom" do
    with_cable_config(polling_interval: "0.5.seconds") do
      assert_equal 0.5, MongoCable.polling_interval
    end
  end

  test "polling interval can be read from a given server config" do
    server_config = { polling_interval: "0.01.seconds" }.with_indifferent_access

    assert_equal 0.01, MongoCable.polling_interval(server_config)
    assert_equal 0.1, MongoCable.polling_interval
  end

  test "silence polling defaults to true" do
    assert MongoCable.silence_polling?
  end

  test "silence polling can be disabled" do
    with_cable_config(silence_polling: false) do
      assert_not MongoCable.silence_polling?
    end

    assert_not MongoCable.silence_polling?({ silence_polling: false }.with_indifferent_access)
  end

  test "store_in is configured to use the cable client by default" do
    assert_equal({ client: :cable }, MongoCable.store_in)
  end

  test "store_in returns configured value" do
    with_cable_config(store_in: { client: "cable" }) do
      assert_equal({ client: :cable }, MongoCable.store_in)
    end
  end

  test "cable config is memoized" do
    MongoCable.reset_config!
    calls = 0
    original = ActionCable.server.config.method(:cable)
    ActionCable.server.config.define_singleton_method(:cable) do
      calls += 1
      original.call
    end

    10.times do
      MongoCable.polling_interval
      MongoCable.silence_polling?
    end

    assert_equal 1, calls
  ensure
    ActionCable.server.config.singleton_class.remove_method(:cable)
  end

  test "reset_config! re-reads the config" do
    assert_equal 0.1, MongoCable.polling_interval

    with_server_cable(polling_interval: "0.5.seconds") do
      assert_equal 0.1, MongoCable.polling_interval

      MongoCable.reset_config!
      assert_equal 0.5, MongoCable.polling_interval
    end
  end

  test "cable config comes from ActionCable.server.config.cable" do
    # e.g. set via config.action_cable.cable = { ... } instead of cable.yml
    with_server_cable(adapter: "mongo_cable", message_retention: "1.hour") do
      MongoCable.reset_config!
      assert_equal 3600, MongoCable.message_ttl_seconds
    end
  end

  test "cable config falls back to config_for(\"cable\")" do
    with_server_cable(nil) do
      with_config_for(message_retention: "3.hours") do
        MongoCable.reset_config!
        assert_equal 10800, MongoCable.message_ttl_seconds
      end
    end
  end

  test "settings use defaults, without memoizing, when no config is available" do
    with_server_cable(nil) do
      with_stubbed(Rails, :application, nil) do
        MongoCable.reset_config!

        assert_equal 86400, MongoCable.message_ttl_seconds
        assert_equal 0.1, MongoCable.polling_interval
        assert MongoCable.autotrim?
        assert MongoCable.silence_polling?
        assert_equal({}, MongoCable.store_in)
      end

      with_config_for(message_retention: "1.hour") do
        assert_equal 3600, MongoCable.message_ttl_seconds
      end
    end
  end

  private

  # Exercises the real lookup path: config is read through
  # ActionCable.server.config.cable, with the memo reset around the block.
  def with_cable_config(**config, &)
    with_server_cable(config) do
      MongoCable.reset_config!
      yield
    end
  ensure
    MongoCable.reset_config!
  end

  def with_server_cable(config)
    server_config = ActionCable.server.config
    original = server_config.cable
    server_config.cable = config&.with_indifferent_access
    yield
  ensure
    server_config.cable = original
  end

  def with_config_for(**config)
    original_method = Rails.application.method(:config_for)

    Rails.application.define_singleton_method(:config_for) do |_file|
      ActiveSupport::OrderedOptions.new.update(config)
    end

    yield
  ensure
    Rails.application.define_singleton_method(:config_for, original_method)
  end

  def capture_logs
    io = StringIO.new
    original = Rails.logger
    Rails.logger = ActiveSupport::Logger.new(io)
    yield
    io.string
  ensure
    Rails.logger = original
  end
end
