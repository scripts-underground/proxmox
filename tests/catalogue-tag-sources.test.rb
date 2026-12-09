#!/usr/bin/env ruby
require 'tempfile'
require_relative '../tools/catalogue-tags'

def rejects(message)
  yield
  abort "expected #{message.inspect}, but accepted invalid input"
rescue ArgumentError => e
  raise unless e.message.include?(message)
end

vocabulary = CatalogueTags.load(File.expand_path('..', __dir__))
page = '_lxc/example.md'
Tempfile.create('catalogue-source-tags') do |script|
  File.write(script.path, %q[var_tags="${var_tags:-photo;file}"] + "\n")
  tags = %w[photo file]
  abort 'did not preserve canonical tag order' unless vocabulary.validate_source(tags, page, script_path: script.path) == tags
  rejects('expected canonical tags') { vocabulary.validate_source(%w[photos file], page) }
  rejects('expected canonical tags') { vocabulary.validate_source(%w[photo photo], page) }
  rejects('unregistered catalogue tags') { vocabulary.validate_source(['invented-test-tag'], page) }
  rejects('must match') { vocabulary.validate_source(%w[file photo], page, script_path: script.path) }
  rejects('must match') { vocabulary.validate_source(%w[photo], page, script_path: script.path) }

  File.write(script.path, %q[var_tags="${var_tags:-photos;file}"] + "\n")
  rejects('must match') { vocabulary.validate_source(tags, page, script_path: script.path) }
  File.write(script.path, %q[var_tags="${var_tags:-photo;file;}"] + "\n")
  rejects('must match') { vocabulary.validate_source(tags, page, script_path: script.path) }
  File.write(script.path, %q[var_tags="${var_tags:-photo;file}"] + "\n" + 'var_tags+=legacy' + "\n")
  rejects('expected one literal') { vocabulary.validate_source(tags, page, script_path: script.path) }
end

puts 'PASS canonical catalogue source tags and var_tags parity'
