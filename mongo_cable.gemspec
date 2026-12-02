require_relative "lib/mongo_cable/version"

Gem::Specification.new do |spec|
  spec.name = "mongo_cable"
  spec.version = MongoCable::VERSION
  spec.authors = ["asgerb"]
  spec.email = ["a@asgerbehnckejacobsen.dk"]
  spec.homepage = "https://github.com/asgerb/mongo_cable"
  spec.summary = "MongoDB-backed Action Cable adapter"
  spec.description = "A MongoDB-based Action Cable adapter inspired by Solid Cable that stores broadcast messages in MongoDB and polls for delivery"
  spec.license = "MIT"

  spec.required_ruby_version = ">= 3.1"

  spec.metadata["allowed_push_host"] = "https://rubygems.org"

  spec.metadata["homepage_uri"] = spec.homepage
  spec.metadata["source_code_uri"] = "https://github.com/asgerb/mongo_cable"
  spec.metadata["changelog_uri"] = "https://github.com/asgerb/mongo_cable/blob/main/CHANGELOG.md"

  spec.files = Dir.chdir(File.expand_path(__dir__)) do
    Dir["{app,config,db,lib}/**/*", "LICENSE", "Rakefile", "CHANGELOG.md", "README.md"]
  end

  rails_version = ">= 7.2"
  spec.add_dependency "actioncable", rails_version
  spec.add_dependency "railties", rails_version
  spec.add_dependency "mongoid", ">= 8.1.6"
  spec.add_dependency "concurrent-ruby", ">= 1.0"
end
