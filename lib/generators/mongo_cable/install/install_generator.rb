module MongoCable
  class InstallGenerator < ::Rails::Generators::Base
    source_root File.expand_path("templates", __dir__)

    def copy_files
      template "config/cable.yml", "config/cable.yml", force: true
    end
  end
end
