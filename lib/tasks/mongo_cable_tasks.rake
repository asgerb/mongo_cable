namespace :mongo_cable do
  desc "Set cable adapter for Mongo Cable"
  task :install do
    Rails::Command.invoke :generate, [ "mongo_cable:install" ]
  end

  desc "Create Mongo Cable indexes and reconcile the TTL index with message_retention/autotrim"
  task sync_indexes: :environment do
    changes = MongoCable::Message.sync_indexes
    namespace = MongoCable::Message.collection.namespace

    if changes.empty?
      puts "Mongo Cable indexes on #{namespace} are up to date."
    else
      changes.each { |change| puts "#{namespace}: #{change}" }
    end
  end
end
