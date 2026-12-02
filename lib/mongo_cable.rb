require "mongo_cable/version"
require "mongo_cable/engine" if defined?(Rails)
require "mongo_cable/railtie" if defined?(Rails)
require "mongoid"

require "action_cable/subscription_adapter/mongo_cable" if defined?(ActionCable)

module MongoCable
  DURATION_UNITS = %w[
    second seconds minute minutes hour hours day days week weeks
  ].freeze

  DURATION_PATTERN = /\A(\d+(?:\.\d+)?)(?:\.|\s+)(#{DURATION_UNITS.join("|")})\z/

  NUMERIC_PATTERN = /\A\d+(?:\.\d+)?\z/

  class << self
    # Settings in this group are process-global: they are read by
    # MongoCable::Message when the class body is evaluated, so they always
    # come from the application-level cable config (see #cable_config).
    def store_in
      store_in = cable_config[:store_in]
      return {} if store_in.blank?

      store_in.to_h.deep_symbolize_keys.deep_transform_values do |value|
        value.is_a?(String) ? value.to_sym : value
      end
    end

    def message_ttl_seconds
      parse_duration(cable_config[:message_retention], default: 1.day, setting: :message_retention).to_i
    end

    def autotrim?
      cable_config[:autotrim] != false
    end

    # Settings in this group can be supplied per Action Cable server: the
    # adapter passes its server's `config.cable` in. Without an argument they
    # fall back to the application-level cable config.
    def polling_interval(config = nil)
      config = cable_config if config.nil?
      parse_duration(config[:polling_interval], default: 0.1.seconds, setting: :polling_interval)
    end

    def silence_polling?(config = nil)
      config = cable_config if config.nil?
      config[:silence_polling] != false
    end

    # The application-level cable config. Sourced from
    # `ActionCable.server.config.cable`, which Action Cable populates from
    # config/cable.yml and which `config.action_cable.cable = {...}` overrides,
    # falling back to `Rails.application.config_for("cable")`.
    #
    # Memoized, because config_for re-reads and re-parses the YAML file on
    # every call. If no config is available yet (e.g. this is called before
    # the Rails application is set up), an empty config is returned and
    # nothing is memoized, so all settings use their defaults.
    def cable_config
      @cable_config ||= load_cable_config
      @cable_config || ActiveSupport::HashWithIndifferentAccess.new
    end

    # Clears the memoized cable config so it's re-read on next access.
    def reset_config!
      @cable_config = nil
    end

    private

    def load_cable_config
      config = action_cable_server_config.presence || application_cable_config.presence
      config&.to_h&.with_indifferent_access
    end

    def action_cable_server_config
      return unless defined?(::ActionCable) && ::ActionCable.respond_to?(:server)

      ::ActionCable.server.config.cable
    end

    def application_cable_config
      return unless defined?(::Rails) && ::Rails.application

      ::Rails.application.config_for("cable")
    rescue RuntimeError
      # config_for raises when config/cable.yml doesn't exist.
      nil
    end

    def parse_duration(duration, default:, setting:)
      parsed =
        case duration
        when nil then return default
        when ActiveSupport::Duration then duration
        when Integer, Float then duration.seconds if duration >= 0
        when String
          value = duration.strip
          return default if value.empty?

          if value.match?(NUMERIC_PATTERN)
            numeric_from(value).seconds
          elsif (match = DURATION_PATTERN.match(value))
            numeric_from(match[1]).public_send(match[2])
          end
        end

      return parsed if parsed

      warn_invalid_duration(setting, duration, default)
      default
    end

    def numeric_from(string)
      string.include?(".") ? string.to_f : string.to_i
    end

    def warn_invalid_duration(setting, duration, default)
      message = "[MongoCable] Could not parse #{setting} #{duration.inspect}, " \
                "falling back to #{default.inspect}"

      if defined?(::Rails) && ::Rails.logger
        ::Rails.logger.warn(message)
      else
        Kernel.warn(message)
      end
    end
  end
end
