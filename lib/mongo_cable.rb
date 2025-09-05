require "mongo_cable/version"
require "mongo_cable/engine" if defined?(Rails)
require "mongo_cable/railtie" if defined?(Rails)
require "mongoid"

require "action_cable/subscription_adapter/mongo_cable" if defined?(ActionCable)

module MongoCable
  class << self
    def store_in
      cable_config.store_in.to_h.deep_transform_values(&:to_sym)
    end

    def polling_interval
      parse_duration(cable_config[:polling_interval], default: 0.1.seconds)
    end

    def message_ttl_seconds
      parse_duration(cable_config[:message_retention], default: 1.day).to_i
    end

    def silence_polling?
      cable_config.silence_polling != false
    end

    def autotrim?
      cable_config.autotrim != false
    end

    private

    def cable_config
      Rails.application.config_for("cable")
    end

    def parse_duration(duration, default:)
      if duration.present?
        *amount, units = duration.to_s.split(".")
        amount.join(".").to_f.public_send(units)
      else
        default
      end
    end
  end
end
