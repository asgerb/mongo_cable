# Configure Rails Environment
ENV["RAILS_ENV"] = "test"

require_relative "../test/dummy/config/environment"
require "rails/test_help"
require "minitest/autorun"

class ActiveSupport::TestCase
  # Temporarily replaces a singleton method. Used instead of Minitest's
  # `stub`, which Minitest 6 no longer ships (it moved to minitest-mock).
  # A callable value is called to produce the result, as with `stub`.
  def with_stubbed(object, name, value)
    original = object.method(name)
    object.define_singleton_method(name) { |*, **| value.respond_to?(:call) ? value.call : value }
    yield
  ensure
    object.define_singleton_method(name, original) if original
  end
end
