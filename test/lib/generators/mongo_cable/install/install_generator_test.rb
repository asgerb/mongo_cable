require "test_helper"
require_relative "../../../../../lib/generators/mongo_cable/install/install_generator"

class MongoCable::InstallGeneratorTest < Rails::Generators::TestCase
  tests MongoCable::InstallGenerator
  destination File.expand_path("../../../../../tmp", __dir__)

  setup :prepare_destination
  setup :run_generator

  test "cable.yml exists" do
    assert_file "config/cable.yml"
  end
end
