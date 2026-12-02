# MongoCable

A MongoDB-backed Action Cable adapter for Rails, inspired by (copy/pasted from) [Solid Cable](https://github.com/rails/solid_cable).

## Overview

MongoCable allows you to use MongoDB as the backend for Action Cable instead of Redis. It stores broadcast messages in a MongoDB collection and uses polling to deliver messages to subscribers, making it perfect for applications that already use MongoDB and want to avoid adding Redis as a dependency.

## Installation

Add MongoCable to your bundle:

```bash
bundle add mongo_cable
```

Run the install task:

```bash
bin/rails mongo_cable:install
```

Lastly set up the indexes needed for autotrimming:

```bash
bin/rails db:mongoid:create_indexes
```

This will configure Mongo Cable as the production cable adapter by overwritting `config/cable.yml`.

You will then have to add the configuration for the cable database/client in config/mongoid.yml:

```yaml
production:
  clients:
    default: &default
      database: myapp_production
      # Other configuration options here...
    cable:
      <<: *default
      database: myapp_production_cable
```

## Single database configuration

Running Mongo Cable in a separate database is recommended, but it's also possible to use a single database for both the app and Action Cable.

1. Remove `store_in` from `config/cable.yml`
2. `bin/rails db:mongoid:create_indexes`

You won't have multiple databases, so mongoid.yml doesn't need to have default and cable clients.

## Configuration

All configuration is managed via the `config/cable.yml` file. By default, it'll be configured like this:

```yaml
development:
  adapter: mongo_cable
  store_in:
    client: cable
  polling_interval: 0.1.seconds
  message_retention: 1.day

test:
  adapter: mongo_cable
  polling_interval: 0.1.seconds
  message_retention: 1.hour

production:
  adapter: mongo_cable
  polling_interval: 0.1.seconds
  message_retention: 1.day
```

The options are:

* `store_in` - Optional storage configuration for the Mongo Cable models. All options [available in Mongoid](https://www.mongodb.com/docs/mongoid/current/configuration/persistence-config/#customize-your-persistence-configuration) can be used.
* `polling_interval` - sets the frequency of the polling interval. (Defaults to 0.1.seconds)
* `message_retention` - sets the retention time for messages kept in the database. Used as the cut-off when trimming is performed. (Defaults to 1.day)
* `autotrim` - sets wether you want Mongo Cable to handle autotrimming messages. (Defaults to true)
* `silence_polling` - whether to silence Mongoid logs emitted when polling (Defaults to true)


## Trimming

Messages are autotrimmed based upon the message_retention setting to determine how long messages are to be kept around. If no message_retention is given or parsing fails, it defaults to 1.day. Messages are trimmed automatically using a [TTL index](https://www.mongodb.com/docs/manual/core/index-ttl/) on `created_at`.

### Indexes

Mongo Cable needs two indexes on its messages collection: `{ channel_hash: 1, _id: 1 }`, which every poll uses, and the TTL index on `{ created_at: 1 }` (only when `autotrim` is enabled). If they are missing, every poll scans the whole collection and messages are never trimmed. Mongo Cable logs a warning once per process when it starts listening and finds the indexes missing or out of date.

`bin/rails db:mongoid:create_indexes` creates the indexes on a fresh install. However, MongoDB will not change the `expireAfterSeconds` of an existing TTL index through index creation: after you change `message_retention`, `db:mongoid:create_indexes` fails with `IndexOptionsConflict`. Likewise, disabling `autotrim` doesn't remove the existing TTL index, so messages keep being trimmed. To create missing indexes and bring existing ones in line with the current configuration, run:

```bash
bin/rails mongo_cable:sync_indexes
```

This creates any missing indexes, updates the TTL in place (using `collMod`) when `message_retention` changed, drops the TTL index when `autotrim` is disabled, and drops indexes declared by earlier versions of Mongo Cable that are no longer used (`channel_1`, `channel_hash_1` and `channel_hash_1_created_at_1`). It only touches the Mongo Cable messages collection and is safe to run on every deploy.

If you are upgrading from an earlier version, you can alternatively drop the unused indexes with Mongoid's `bin/rails db:mongoid:remove_undefined_indexes`, but note that this task removes undeclared indexes from every Mongoid model in your application, not just Mongo Cable's.

## Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/asgerb/mongo_cable.

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).
