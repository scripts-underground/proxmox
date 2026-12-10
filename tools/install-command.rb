require 'json'

# The site and MCP both fill in the same shell template. Only the MCP adds
# default mode and validated variable overrides before the shared command.
module InstallCommand
  TEMPLATE = JSON.parse(File.read(File.expand_path('../_data/install-command.json', __dir__))).fetch('template').freeze

  def self.quote(value)
    "'#{value.gsub("'") { "'\\''" }}'"
  end

  def self.render(base, path)
    format(TEMPLATE, base: quote(base), path: quote(path))
  end
end
