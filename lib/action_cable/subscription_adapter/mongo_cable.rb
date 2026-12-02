require "action_cable/subscription_adapter/base"
require "action_cable/subscription_adapter/channel_prefix"
require "action_cable/subscription_adapter/subscriber_map"
require "concurrent/atomic/semaphore"

module ActionCable
  module SubscriptionAdapter
    class MongoCable < ::ActionCable::SubscriptionAdapter::Base
      prepend ::ActionCable::SubscriptionAdapter::ChannelPrefix

      def initialize(*)
        super
        @listener = nil
      end

      def broadcast(channel, payload)
        ::MongoCable::Message.broadcast(channel, payload)
      end

      def subscribe(channel, callback, success_callback = nil)
        listener.add_subscriber(channel, callback, success_callback)
      end

      def unsubscribe(channel, callback)
        listener.remove_subscriber(channel, callback)
      end

      delegate :shutdown, to: :listener

      private
        def listener
          @listener || @server.mutex.synchronize do
            ::MongoCable::Message.check_indexes_once
            @listener ||= Listener.new(
              @server.event_loop,
              @server.logger,
              polling_interval: ::MongoCable.polling_interval(@server.config.cable)
            )
          end
        end

        class Listener < ::ActionCable::SubscriptionAdapter::SubscriberMap
          Stop = Class.new(Exception)

          # Upper bound, in seconds, for the delay between retries after
          # consecutive polling failures.
          MAX_RETRY_DELAY = 5

          attr_reader :polling_interval

          def initialize(event_loop, logger = nil, polling_interval: ::MongoCable.polling_interval)
            super()

            @event_loop = event_loop
            @logger = logger
            @polling_interval = polling_interval.to_f

            # Critical section begins with 0 permits. It can be understood as
            # being "normally held" by the listener thread. It is released
            # for specific sections of code, rather than acquired.
            @critical = Concurrent::Semaphore.new(0)

            @thread = Thread.new do
              Thread.current.name = "mongo_cable_listener"
              Thread.current.report_on_exception = true

              listen
            end
          end

          def listen
            failures = 0

            loop do
              begin
                instance = interruptible { Rails.application.executor.run! }
                with_polling_volume { broadcast_messages }

                log_recovery(failures) if failures > 0
                failures = 0
              rescue StandardError => error
                # Stop inherits from Exception, so it is never caught here.
                # Anything else (e.g. a Mongo failover or socket error) must
                # not end the listener thread, or this process would stop
                # delivering broadcasts until it is restarted.
                failures += 1
                log_polling_error(error, failures)
              ensure
                instance.complete! if instance
              end

              delay = failures.zero? ? polling_interval : retry_delay(failures)
              interruptible { sleep delay }
            end
          rescue Stop
          ensure
            @critical.release
          end

          def interruptible
            @critical.release
            yield
          ensure
            @critical.acquire
          end

          def shutdown
            @critical.acquire
            # We have the critical permit, and so the listen thread must be
            # safe to interrupt.
            thread.raise(Stop)
            @critical.release
            thread.join
          end

          def add_channel(channel, on_success)
            channels[channel] = last_message_id
            event_loop.post(&on_success) if on_success
          end

          def remove_channel(channel)
            channels.delete(channel)
          end

          def invoke_callback(*)
            event_loop.post { super }
          end

          private
            attr_reader :event_loop, :thread
            attr_writer :last_id

            def last_id
              @last_id ||= last_message_id
            end

            def last_message_id
              latest = ::MongoCable::Message.order_by(id: :desc).limit(1).first
              latest&.id || BSON::ObjectId.from_time(Time.at(0))
            end

            def channels
              @channels ||= Concurrent::Map.new
            end

            def broadcast_messages
              current_channels = channels.dup

              ::MongoCable::Message.
                broadcastable(current_channels.keys, last_id).
                each do |message|
                  should_broadcast_message = false
                  channels.compute_if_present(message.channel) do |channel_last_id|
                    break if channel_last_id >= message.id

                    should_broadcast_message = true
                    message.id
                  end

                  broadcast(message.channel, message.payload) if should_broadcast_message
                  self.last_id = message.id
                end
            end

            # Runs the block exactly once, silencing the Mongoid and Mongo
            # driver loggers where they support it. A plain ::Logger doesn't
            # implement #silence, so it is left as it is.
            def with_polling_volume(&block)
              return yield unless ::MongoCable.silence_polling?

              silenceable_loggers.reduce(block) do |inner, logger|
                -> { logger.silence { inner.call } }
              end.call
            end

            def silenceable_loggers
              loggers = [ Mongoid.logger ]
              loggers << Mongo::Logger.logger if defined?(Mongo::Logger)
              loggers.compact.uniq.select { |logger| logger.respond_to?(:silence) }
            end

            def retry_delay(failures)
              base = [ polling_interval, 0.1 ].max
              [ base * (2**[ failures, 10 ].min), MAX_RETRY_DELAY ].min
            end

            def logger
              @logger || Rails.logger
            end

            def log_polling_error(error, failures)
              logger&.error do
                "[MongoCable] Listener failed to poll for messages " \
                  "(#{pluralize_failures(failures)}, retrying in #{retry_delay(failures).round(2)}s): " \
                  "#{error.class}: #{error.message}\n#{Array(error.backtrace).first(10).join("\n")}"
              end
            rescue StandardError
              # A broken logger must not take down the listener.
            end

            def log_recovery(failures)
              logger&.info { "[MongoCable] Listener resumed polling after #{pluralize_failures(failures)}" }
            rescue StandardError
              # A broken logger must not take down the listener.
            end

            def pluralize_failures(failures)
              "#{failures} consecutive #{failures == 1 ? "failure" : "failures"}"
            end
        end
    end
  end
end
