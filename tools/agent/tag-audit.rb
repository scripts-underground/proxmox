#!/usr/bin/env ruby
# Read-only lexical review candidates, NOT semantic tag validation or auto-fixes.
require 'json'
require 'yaml'

root = File.expand_path('../..', __dir__)
catalogue = JSON.parse(File.read(File.join(root, 'scripts.json'))).fetch('scripts').select { |s| s['type'] == 'lxc' }
aliases = YAML.safe_load(File.read(File.join(root, 'tools/agent/tags.yml'))).fetch('aliases')
words = ->(text) { text.gsub(/([a-z])([A-Z])/, '\1 \2').downcase.scan(/[a-z0-9]+/).join(' ') }
candidates = catalogue.flat_map do |script|
  text = " #{words.call([script['title'], script['description']].join(' '))} "
  script.fetch('tags').filter_map do |tag|
    names = [tag] + aliases.filter_map { |old, canonical| old if Array(canonical).include?(tag) }
    next if names.any? { |name| text.include?(" #{words.call(name)} ") }
    {'slug' => script['slug'], 'tag' => tag, 'aliases_checked' => names - [tag], 'description' => script['description']}
  end
end
puts JSON.pretty_generate({'scripts' => catalogue.size, 'pairs' => catalogue.sum { |s| s['tags'].size },
                           'candidate_count' => candidates.size, 'candidates' => candidates})
