desc "Set cable adapter for Mongo Cable"
namespace :mongo_cable do
  task :install do
    Rails::Command.invoke :generate, [ "mongo_cable:install" ]
  end
end
