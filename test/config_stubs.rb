module ConfigStubs
  extend ActiveSupport::Concern

  class ConfigStub
    def initialize(**)
      @config = ActiveSupport::OrderedOptions.new.
                update({ adapter: :test }.merge(**))
    end

    def config_for(_file)
      @config
    end

    def executor
      @executor ||= ExectorStub.new
    end

    class ExectorStub
      def run!
      end
    end
  end

  # Stubs Rails.application.config_for("cable"). MongoCable memoizes its
  # config and prefers ActionCable.server.config.cable, so that is cleared
  # for the duration of the block and the memo is reset on both sides.
  def with_cable_config(**)
    original_cable = ActionCable.server.config.cable
    ActionCable.server.config.cable = nil
    MongoCable.reset_config!

    Rails.stub(:application, ConfigStub.new(**)) { yield }
  ensure
    ActionCable.server.config.cable = original_cable
    MongoCable.reset_config!
  end
end
