# MongoCable

A MongoDB-backed Action Cable adapter for Rails, inspired by (copy/pasted from) [Solid Cable](https://github.com/rails/solid_cable).

## Overview

MongoCable allows you to use MongoDB as the backend for Action Cable instead of Redis. It stores broadcast messages in a MongoDB collection and uses polling to deliver messages to subscribers, making it perfect for applications that already use MongoDB and want to avoid adding Redis as a dependency.

## Installation

1. Add MongoCable to your bundle:

   ```bash
   bundle add mongo_cable
   ```

2. Run the install task:

   ```bash
   bin/rails mongo_cable:install
   ```

   This writes `config/cable.yml`, configuring Mongo Cable as the production cable adapter. **It overwrites any existing `config/cable.yml` without prompting**, so back up or commit your current file first if you have customised it.

3. Add a `cable` client to `config/mongoid.yml`. The generated `config/cable.yml` tells Mongo Cable to store its messages using a Mongoid client named `cable` (`store_in: client: cable`), so that client must exist:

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

4. Create the indexes:

   ```bash
   bin/rails db:mongoid:create_indexes
   ```

   These indexes back the query each server process runs when polling for new messages, as well as the TTL index used to trim old messages. This step will fail if the `cable` client from step 3 is not configured yet.

## Single database configuration

Running Mongo Cable in a separate database is recommended, but it's also possible to use a single database for both the app and Action Cable.

1. Add the gem and run the install task as described above.
2. Remove `store_in` from the production section of `config/cable.yml`. Mongo Cable will then use Mongoid's `default` client.
3. Skip adding a `cable` client to `config/mongoid.yml`.
4. Run `bin/rails db:mongoid:create_indexes`.

## Configuration

All configuration is managed via the `config/cable.yml` file (or `config.action_cable.cable`, which takes precedence). Durations accept `N.unit` (seconds/minutes/hours/days/weeks), `N unit`, or a plain number of seconds. The install task generates the following:

```yaml
development:
  adapter: async

test:
  adapter: test

production:
  adapter: mongo_cable
  store_in:
    client: cable
  polling_interval: 0.1.seconds
  message_retention: 1.day
```

Only production uses Mongo Cable by default; development uses Action Cable's in-process `async` adapter and test uses the `test` adapter. To use Mongo Cable in another environment, set `adapter: mongo_cable` there and add the matching options.

Durations are written as `<number>.<unit>`, e.g. `0.5.seconds`, `30.minutes` or `1.day`.

The options are:

* `store_in` - Optional storage configuration for the `MongoCable::Message` model, passed to Mongoid's `store_in` (e.g. `client`, `database`, `collection`). See the [Mongoid documentation](https://www.mongodb.com/docs/mongoid/current/configuration/persistence-config/#customize-your-persistence-configuration). If omitted, Mongoid's defaults (the `default` client) are used.
* `polling_interval` - how long the listener waits between polls for new messages. (Defaults to `0.1.seconds`)
* `message_retention` - how long messages are kept in the database before being trimmed. (Defaults to `1.day`)
* `autotrim` - whether Mongo Cable should create the TTL index that trims old messages. If set to `false`, messages are never removed automatically and you are responsible for cleaning up the collection. (Defaults to `true`)
* `silence_polling` - whether to silence Mongoid log output while polling. (Defaults to `true`)

Each server process running Action Cable has its own listener that queries MongoDB once every `polling_interval`. A shorter interval delivers broadcasts with less latency but increases the query load on your database, roughly in proportion to the number of processes, so consider raising it if you run many processes.

## Trimming

Messages are autotrimmed based upon the message_retention setting to determine how long messages are to be kept around. If no message_retention is given or parsing fails, it defaults to 1.day. Messages are trimmed automatically using a [TTL index](https://www.mongodb.com/docs/manual/core/index-ttl/).

## Contributing

Bug reports and pull requests are welcome on GitHub at https://github.com/asgerb/mongo_cable.

## License

The gem is available as open source under the terms of the [MIT License](https://opensource.org/licenses/MIT).
