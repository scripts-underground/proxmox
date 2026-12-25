require 'json'
require 'fileutils'
require_relative '../tools/catalogue-tags'
require_relative '../tools/agent-artifacts'
require_relative '../tools/install-command'
require_relative 'catalogue_entries'

module InstallCommandFilter
  def install_command(path, base)
    InstallCommand.render(base, path)
  end
end

Liquid::Template.register_filter(InstallCommandFilter)

# Thin loader — reads the pre-committed scripts.json produced by
# tools/regen-scripts-json.rb. No git, no frontmatter scanning,
# no generation. Sorted alphabetically by the tool.
# The post_write hook also publishes the derived agent contract.

Jekyll::Hooks.register :site, :post_read do |site|
  scripts_path = File.join(site.source, 'scripts.json')
  unless File.exist?(scripts_path)
    raise Jekyll::Errors::FatalException,
      "scripts.json not found"
  end

  data = JSON.parse(File.read(scripts_path))
  site.data['scripts_index'] = data
  # _config.dev.yml can point the pages at a local server instead.
  site.config['scripts_base_url'] ||= AgentArtifacts.scripts_base(site.source)

  # Server-rendered cards and details use the same display tags as scripts.json.
  registry = CatalogueTags.new(site.data.fetch('tags'))
  entries = CatalogueEntries.index(data['scripts'])
  site.collections.each_value do |collection|
    next unless %w[lxc addon pve vm].include?(collection.label)

    collection.docs.each do |doc|
      doc.data['tags'] = registry.normalize(doc.data.fetch('tags', []), doc.relative_path)
      page_data = CatalogueEntries.page_data(entries, collection.label, doc.data['slug'])
      if page_data
        doc.data.merge!(page_data)
      else
        Jekyll.logger.error 'Catalogue:', "#{doc.relative_path} is not in scripts.json; run tools/regen-scripts-json.rb"
      end
    end
  end
end

def artifact_site_url(site)
  Liquid::Template.parse("{{ '' | absolute_url }}").render!({}, registers: { site: site })
end

Jekyll::Hooks.register :site, :post_write do |site|
  scripts_src = File.join(site.source, 'scripts.json')
  scripts_dst = File.join(site.dest, 'scripts.json')
  FileUtils.cp(scripts_src, scripts_dst) if File.exist?(scripts_src)

  ast_src = File.join(site.source, '_ast')
  ast_dst = File.join(site.dest, 'ast')
  if File.exist?(ast_src)
    FileUtils.rm_rf(ast_dst) if File.exist?(ast_dst)
    FileUtils.cp_r(ast_src, ast_dst)
  end

  AgentArtifacts.generate(root: site.source, out_dir: site.dest, site_url: artifact_site_url(site))
end
