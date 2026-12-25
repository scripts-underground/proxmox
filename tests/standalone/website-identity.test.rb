#!/usr/bin/env ruby
# Page data rendered by Jekyll comes from the entry with the same collection and slug.
require 'json'
require_relative '../../_plugins/catalogue_entries'

def check(actual, expected, message)
  abort "FAIL #{message}: expected #{expected.inspect}, got #{actual.inspect}" unless actual == expected
  puts "PASS #{message}"
end

scripts = JSON.parse(File.read(File.expand_path('../../scripts.json', __dir__))).fetch('scripts')
entries = CatalogueEntries.index(scripts)
%w[coolify dockge dokploy komodo phpmyadmin runtipi].each do |slug|
  %w[addon lxc].each do |collection|
    entry = scripts.find { |script| script['type'] == collection && script['slug'] == slug }
    check(CatalogueEntries.page_data(entries, collection, slug), entry.slice(*CatalogueEntries::FIELDS), "#{collection}/#{slug}")
  end
end

only_lxc = CatalogueEntries.index([{'type' => 'lxc', 'slug' => 'coolify', 'git_repo' => 'owner/repo'}])
check(CatalogueEntries.page_data(only_lxc, 'lxc', 'coolify'), {'git_repo' => 'owner/repo'}, 'exact entry')
check(CatalogueEntries.page_data(only_lxc, 'addon', 'coolify'), nil, 'no entry from another collection')
