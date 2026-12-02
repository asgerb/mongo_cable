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
            @listener ||= Listener.new(
              @server.event_loop,
              polling_interval: ::MongoCable.polling_interval(@server.config.cable)
            )
          end
        end

        class Listener < ::ActionCable::SubscriptionAdapter::SubscriberMap
          Stop = Class.new(Exception)

          attr_reader :polling_interval

          def initialize(event_loop, polling_interval: ::MongoCable.polling_interval)
            super()

            @event_loop = event_loop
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
            loop do
              begin
                instance = interruptible { Rails.application.executor.run! }
                with_polling_volume { broadcast_messages }
              ensure
                instance.complete! if instance
              end

              interruptible { sleep polling_interval }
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

            def with_polling_volume
              if ::MongoCable.silence_polling? && Mongoid.logger
                Mongoid.logger.silence { yield }
              else
                yield
              end
            end
        end
    end
  end
end
