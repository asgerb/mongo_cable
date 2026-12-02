module MongoCable
  class Message
    include Mongoid::Document
    include Mongoid::Timestamps::Created

    # Serves the `broadcastable` scope: channel_hash $in [...], _id > last_id,
    # sorted by _id. "Latest message" lookups use the default _id index.
    POLLING_INDEX_KEY = { channel_hash: 1, _id: 1 }.freeze
    # TTL index used for autotrimming when `autotrim` is enabled.
    TTL_INDEX_KEY = { created_at: 1 }.freeze
    # Indexes declared by earlier versions that no query uses any more.
    LEGACY_INDEX_KEYS = [
      { channel: 1 },
      { channel_hash: 1 },
      { channel_hash: 1, created_at: 1 }
    ].freeze

    SYNC_INDEXES_COMMAND = "bin/rails mongo_cable:sync_indexes".freeze

    store_in(**MongoCable.store_in) if MongoCable.store_in.present?

    field :channel, type: String
    field :payload, type: String
    field :channel_hash, type: Integer

    scope :broadcastable, ->(channels, from_id) {
      where(:channel_hash.in => channel_hashes_for(channels))
        .where(:_id.gte => from_id)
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

      # The indexes this model should have, given the current cable config,
      # as [key, mongoid_options] pairs.
      def index_definitions
        definitions = [ [ POLLING_INDEX_KEY, {} ] ]
        if MongoCable.autotrim?
          definitions << [ TTL_INDEX_KEY, { expire_after_seconds: MongoCable.message_ttl_seconds } ]
        end
        definitions
      end

      # Creates missing indexes and reconciles existing ones with the current
      # config. Unlike `db:mongoid:create_indexes`, this handles a changed
      # `message_retention` (collMod on the TTL index), a disabled `autotrim`
      # (drops the TTL index) and drops indexes declared by older versions.
      #
      # Returns a list of human readable descriptions of the changes made.
      def sync_indexes
        changes = []
        existing = existing_indexes

        if (ttl_index = find_index(existing, TTL_INDEX_KEY))
          if MongoCable.autotrim?
            ttl = MongoCable.message_ttl_seconds
            if !ttl_index.key?("expireAfterSeconds")
              collection.indexes.drop_one(ttl_index["name"])
              changes << "Dropped non-TTL index #{ttl_index["name"]} so it can be recreated as a TTL index"
            elsif ttl_index["expireAfterSeconds"] != ttl
              collection.database.command(
                collMod: collection.name,
                index: { keyPattern: TTL_INDEX_KEY, expireAfterSeconds: ttl }
              )
              changes << "Changed expireAfterSeconds on #{ttl_index["name"]} from #{ttl_index["expireAfterSeconds"]} to #{ttl}"
            end
          elsif ttl_index.key?("expireAfterSeconds")
            collection.indexes.drop_one(ttl_index["name"])
            changes << "Dropped TTL index #{ttl_index["name"]} (autotrim is disabled)"
          end
        end

        LEGACY_INDEX_KEYS.each do |key|
          if (legacy = find_index(existing, key))
            collection.indexes.drop_one(legacy["name"])
            changes << "Dropped unused index #{legacy["name"]}"
          end
        end

        current = existing_indexes
        index_definitions.each do |key, options|
          next if find_index(current, key)

          collection.indexes.create_one(key, driver_index_options(options))
          changes << "Created index #{index_name_for(key)}"
        end

        changes
      end

      # Describes how the indexes in the database differ from what the
      # current config expects. An empty list means everything is in order.
      def index_problems
        existing = existing_indexes
        problems = []

        index_definitions.each do |key, options|
          index = find_index(existing, key)
          if index.nil?
            problems << "missing index #{key.to_json}"
          elsif options[:expire_after_seconds] && index["expireAfterSeconds"] != options[:expire_after_seconds]
            problems << "TTL index #{index["name"]} has expireAfterSeconds #{index["expireAfterSeconds"].inspect}, " \
                        "expected #{options[:expire_after_seconds]}"
          end
        end

        if !MongoCable.autotrim? && (ttl_index = find_index(existing, TTL_INDEX_KEY))&.key?("expireAfterSeconds")
          problems << "TTL index #{ttl_index["name"]} still exists but autotrim is disabled"
        end

        problems
      end

      # Logs a warning (once per process, in a background thread) if the
      # indexes don't match the config. Never raises.
      def check_indexes_once
        return unless index_check_pending.make_false

        Thread.new do
          Thread.current.name = "mongo_cable_index_check"
          Thread.current.report_on_exception = false
          check_indexes
        end
      end

      def check_indexes
        problems = index_problems
        return if problems.empty?

        index_check_logger&.warn(
          "[MongoCable] Indexes on #{collection.namespace} don't match the configuration: " \
          "#{problems.join("; ")}. Polling may scan the whole collection and messages may not be trimmed. " \
          "Run `#{SYNC_INDEXES_COMMAND}` to fix."
        )
      rescue StandardError => e
        index_check_logger&.debug("[MongoCable] Skipped index check: #{e.class}: #{e.message}")
      end

      private
        attr_reader :index_check_pending

        def index_check_logger
          defined?(Rails) && Rails.respond_to?(:logger) && Rails.logger || Mongoid.logger
        end

        def existing_indexes
          collection.indexes.to_a
        rescue Mongo::Error::OperationFailure => e
          raise unless e.code == 26 # NamespaceNotFound

          []
        end

        def find_index(indexes, key)
          key = key.map { |field, direction| [ field.to_s, direction ] }
          indexes.find { |index| index["key"].to_a == key }
        end

        def index_name_for(key)
          key.map { |field, direction| "#{field}_#{direction}" }.join("_")
        end

        def driver_index_options(options)
          options.transform_keys { |option| option == :expire_after_seconds ? :expire_after : option }
        end
    end

    index_definitions.each { |key, options| index(key, options) }

    @index_check_pending = Concurrent::AtomicBoolean.new(true)
  end
end
