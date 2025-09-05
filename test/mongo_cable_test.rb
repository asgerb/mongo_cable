require "test_helper"

class MongoCableTest < ActiveSupport::TestCase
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

  test "polling interval defaults to 0.1" do
    assert_equal 0.1, MongoCable.polling_interval
  end

  test "polling interval custom" do
    with_cable_config(polling_interval: "0.5.seconds") do
      assert_equal 0.5, MongoCable.polling_interval
    end
  end

  test "silence polling defaults to true" do
    assert MongoCable.silence_polling?
  end

  test "store_in is configured to use the cable client by default" do
    assert_equal({ client: :cable }, MongoCable.store_in)
  end

  test "store_in returns configured value" do
    with_cable_config(store_in: { client: "cable" }) do
      assert_equal({ client: :cable }, MongoCable.store_in)
    end
  end

  private

  def with_cable_config(**config)
    original_method = Rails.application.method(:config_for)

    Rails.application.define_singleton_method(:config_for) do |_file|
      ActiveSupport::OrderedOptions.new.update(config)
    end

    yield
  ensure
    Rails.application.define_singleton_method(:config_for, original_method)
  end
end
