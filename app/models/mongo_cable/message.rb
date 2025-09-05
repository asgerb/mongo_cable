module MongoCable
  class Message
    include Mongoid::Document
    include Mongoid::Timestamps::Created

    store_in(**MongoCable.store_in) if MongoCable.store_in.present?

    field :channel, type: String
    field :payload, type: String
    field :channel_hash, type: Integer

    index({ channel: 1 })
    index({ channel_hash: 1 })
    index({ channel_hash: 1, created_at: 1 })
    index({ channel_hash: 1, _id: 1 })

    if MongoCable.autotrim?
      index({ created_at: 1 }, expire_after_seconds: -> { MongoCable.message_ttl_seconds })
    end

    scope :broadcastable, ->(channels, last_id) {
      where(:channel_hash.in => channel_hashes_for(channels))
        .where(:_id.gt => last_id)
        .asc(:_id)
    }

    class << self
      def broadcast(channel, payload)
        collection.insert_one(
          channel:,
          payload:,
          channel_hash: channel_hash_for(channel),
          created_at: Time.current
        )
      end

      def channel_hashes_for(channels)
        channels.map { |channel| channel_hash_for(channel) }
      end

      def channel_hash_for(channel)
        Digest::SHA256.digest(channel.to_s).unpack1("q>")
      end
    end
  end
end
