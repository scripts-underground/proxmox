#!/usr/bin/env ruby
# Public, read-only LXC contract. No shell evaluation and no network access.
require 'json'
require 'yaml'
require 'digest'
require 'fileutils'
require 'time'
require 'optparse'
require_relative 'agent/evidence'

module AgentArtifacts
  class Error < StandardError; end

  def self.enabled_mirrors(mirrors)
    mirrors.reject { |_, m| m['enabled'] == false }.transform_values do |m|
      {'url' => m.fetch('url').gsub('{owner}', 'scripts-underground').gsub('{repo}', 'proxmox')}
    end
  end

  # Load all inputs once. AST source identity prevents publishing stale defaults.
  class Loader
    attr_reader :root, :scripts, :registry, :mirrors, :documents, :asts, :sources

    def initialize(root)
      @root = root
      @text, @lines = {}, {}
      @scripts = JSON.parse(read('scripts.json')).fetch('scripts').select { |s| s['type'] == 'lxc' }.sort_by { |s| s.fetch('slug') }
      raise Error, 'duplicate LXC slug in scripts.json' unless @scripts.map { |s| s['slug'] }.uniq.size == @scripts.size
      @registry = YAML.safe_load(read('tools/agent/lxc-variables.yml'))
      @mirrors = AgentArtifacts.enabled_mirrors(YAML.safe_load(read('_data/mirrors.yml')))
      @documents, @asts, @sources = {}, {}, {}
      @scripts.each do |script|
        slug = script.fetch('slug')
        raise Error, "invalid LXC slug #{slug.inspect}" unless /\A[a-z0-9][a-z0-9._-]*\z/.match?(slug)
        md = read("_lxc/#{slug}.md")
        match = /\A---\s*\n(.*?)\n---\s*\n(.*)\z/m.match(md)
        raise Error, "_lxc/#{slug}.md: missing frontmatter" unless match
        @documents[slug] = [YAML.safe_load(match[1]) || {}, match[2].strip]
        @asts[slug] = JSON.parse(read("_ast/lxc/#{slug}.json"))
        @sources[slug] = File.binread(File.join(root, "scripts/lxc/#{slug}.sh"))
        raise Error, "#{slug}: stale AST source; regenerate _ast first" unless @asts[slug].fetch('source').b == @sources[slug]
      end
    end

    def read(path)
      @text[path] ||= File.read(File.join(root, path))
    end

    def lines(path)
      @lines[path] ||= read(path).lines
    end

    def overrides(slug)
      asts.fetch(slug).fetch('assigns').select { |a| a['name'].start_with?('var_') && a['value_is_param_default'] }
    end
  end

  # Domain semantics are shared by every descriptor; values always remain strings.
  module Domain
    KINDS = %w[enum integer string git_ref git_repo commit].freeze
    FORMATS = %w[ipv4 ipv4_network absolute_path].freeze
    KEYS = %w[kind values min max pattern suggestions allow_empty max_length format].freeze

    def self.check!(domain, context)
      raise Error, "#{context}: descriptor without a domain" unless domain.is_a?(Hash) && KINDS.include?(domain['kind'])
      unknown = domain.keys - KEYS
      raise Error, "#{context}: unknown domain fields #{unknown.join(', ')}" unless unknown.empty?
      raise Error, "#{context}: enum requires string values" if domain['kind'] == 'enum' && (!domain['values'].is_a?(Array) || domain['values'].empty? || !domain['values'].all? { |v| v.is_a?(String) })
      raise Error, "#{context}: unknown domain format" if domain['format'] && !FORMATS.include?(domain['format'])
      %w[min max max_length].each do |key|
        raise Error, "#{context}: #{key} must be an integer" if domain.key?(key) && !domain[key].is_a?(Integer)
      end
      raise Error, "#{context}: inverted integer bounds" if domain['min'] && domain['max'] && domain['min'] > domain['max']
      raise Error, "#{context}: allow_empty must be boolean" if domain.key?('allow_empty') && ![true, false].include?(domain['allow_empty'])
      Regexp.new(domain['pattern']) if domain['pattern']
    rescue RegexpError => e
      raise Error, "#{context}: invalid domain pattern: #{e.message}"
    end

    def self.ipv4?(value, cidr: false)
      address, prefix, extra = value.split('/', -1)
      return false if extra || (cidr ? prefix.nil? : !prefix.nil?)
      return false unless /\A[0-9]{1,3}(\.[0-9]{1,3}){3}\z/.match?(address)
      return false unless address.split('.').all? { |o| o.to_i <= 255 }
      !cidr || (/\A[0-9]{1,2}\z/.match?(prefix) && prefix.to_i.between?(1, 32))
    end

    def self.valid?(value, domain)
      return false unless value.is_a?(String)
      return true if value.empty? && domain['allow_empty']
      if domain['pattern']
        match = Regexp.new(domain['pattern']).match(value)
        return false unless match && match.begin(0).zero? && match.end(0) == value.length
      end
      return false if domain['max_length'] && value.length > domain['max_length']
      case domain.fetch('kind')
      when 'enum'
        return false unless domain.fetch('values').include?(value)
      when 'integer'
        return false unless /\A[0-9]+\z/.match?(value)
        return false if domain['min'] && value.to_i < domain['min']
        return false if domain['max'] && value.to_i > domain['max']
      when 'git_ref'
        # git-check-ref-format --allow-onelevel semantics, without running git.
        return false if value.empty? || value == '@' || value.end_with?('.', '/') || value.start_with?('-', '/')
        return false if /[\x00-\x20\x7f~^:?*\[\\]/.match?(value) || value.include?('..') || value.include?('@{') || value.include?('//')
        return false if value.split('/').any? { |part| part.start_with?('.') || part.end_with?('.lock') }
      when 'git_repo'
        return false unless /\A[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+\z/.match?(value)
      when 'commit'
        return false unless /\A[A-Fa-f0-9]{7,40}\z/.match?(value)
      end
      case domain['format']
      when 'ipv4'
        return false unless ipv4?(value)
      when 'ipv4_network'
        return true if value == 'dhcp'
        parts = value.split('-', -1)
        return false unless parts.size.between?(1, 2) && parts.all? { |part| ipv4?(part, cidr: true) }
      when 'absolute_path'
        return false unless value.start_with?('/') && value != '/' && !/[\x00-\x1f\x7f]/.match?(value)
        return false if value.include?('//') || value.split('/').any? { |part| ['.', '..'].include?(part) }
      end
      true
    end
  end

  class DescriptorBuilder
    def initialize(loader)
      @loader = loader
      @evidence = SourceEvidence.new(loader)
      registry = loader.registry
      raise Error, 'registry must contain framework/conventions/scripts/metadata_only' unless registry.keys.sort == %w[conventions framework metadata_only scripts]
      @framework = entries(registry.fetch('framework'), 'framework')
      @conventions = entries(registry.fetch('conventions'), 'conventions')
      @metadata = entries(registry.fetch('metadata_only'), 'metadata_only', domain: false)
      overlap = @framework.keys & @conventions.keys
      raise Error, "framework/conventions conflict: #{overlap.join(', ')}" unless overlap.empty?
      @annotations = registry.fetch('scripts').to_h do |slug, annotations|
        raise Error, "registry names unknown script #{slug}" unless loader.asts.key?(slug)
        names = loader.overrides(slug).map { |a| a['name'] }
        parsed = entries(annotations, "scripts/#{slug}")
        parsed.each_key { |name| raise Error, "#{slug}: registry names unknown variable #{name}" unless names.include?(name) }
        [slug, parsed]
      end
      validate_references!
    end

    def entries(rows, context, domain: true)
      result = {}
      rows.each do |row|
        name = row.fetch('name')
        raise Error, "#{context}: invalid variable #{name}" unless /\Avar_[a-z0-9_]+\z/.match?(name)
        raise Error, "#{context}: duplicate variable #{name}" if result.key?(name)
        Domain.check!(row['domain'], "#{context}/#{name}") if domain
        raise Error, "#{context}/#{name}: missing label/help" if domain && (!row['label'].is_a?(String) || !row.key?('help'))
        raise Error, "#{context}/#{name}: missing metadata_only reason" if !domain && !row['reason'].is_a?(String)
        if row.key?('rules')
          unless row['rules'].is_a?(Array) && row['rules'].all? { |rule|
            rule.is_a?(Hash) && (rule.keys - %w[kind message variables]).empty? &&
              rule['kind'].is_a?(String) && rule['message'].is_a?(String) &&
              (!rule.key?('variables') || (rule['variables'].is_a?(Array) && rule['variables'].all? { |v| v.is_a?(String) }))
          }
            raise Error, "#{context}/#{name}: invalid rule fields (expected kind, message, optional variables)"
          end
        end
        raise Error, "#{context}/#{name}: missing evidence" unless row['evidence'].is_a?(Array) && !row['evidence'].empty?
        row['evidence'].each { |e| evidence(e) }
        result[name] = row
      end
      result
    end

    def evidence(reference)
      @evidence.resolve(reference)
    end

    def validate_references!
      declared = @loader.scripts.flat_map { |s| @loader.overrides(s['slug']).map { |a| a['name'] } }.uniq
      @framework.each do |name, entry|
        # At least one citation must point to an actual parameter read, not just
        # an allowlist, case label, comment or variable name in another record.
        reads = /\$(?:\{#{Regexp.escape(name)}(?=[^a-zA-Z0-9_]|$)|#{Regexp.escape(name)}(?![a-zA-Z0-9_]))/
        unless entry['evidence'].map { |e| evidence(e) }.any? { |e|
          line = @loader.lines(e['file'])[e['line'] - 1]
          e['file'] == 'misc/build.func' && !line.lstrip.start_with?('#') && reads.match?(line)
        }
          raise Error, "framework registry names unknown variable #{name} (no cited build.func read)"
        end
        raise Error, "#{name}: missing framework default" unless entry['default'].is_a?(Hash)
        validate_default!(entry['default'], entry['domain'], "framework/#{name}")
      end
      (@conventions.keys + @metadata.keys).each do |name|
        raise Error, "registry names unknown variable #{name}" unless declared.include?(name)
      end
      overlap = @metadata.keys & (@framework.keys + @conventions.keys + @annotations.values.flat_map(&:keys))
      raise Error, "metadata_only conflicts with input annotations: #{overlap.join(', ')}" unless overlap.empty?
    end

    def validate_default!(default, domain, context)
      unless %w[literal expression host_derived none].include?(default['kind']) && (!default.key?('operator') || %w[:- -].include?(default['operator']))
        raise Error, "#{context}: invalid default descriptor"
      end
      if default['kind'] == 'literal' && !Domain.valid?(default['value'], domain)
        raise Error, "#{context}: literal default #{default['value'].inspect} outside domain #{domain.inspect}"
      end
    end

    def build(script)
      slug = script.fetch('slug')
      assigns = @loader.overrides(slug).group_by { |a| a['name'] }
      expected = script.fetch('overrides').sort
      raise Error, "#{slug}: scripts.json overrides differ from AST; regenerate catalogue" unless expected == assigns.keys.sort
      ((@framework.keys + assigns.keys).uniq - @metadata.keys).sort.map do |name|
        base = @framework[name] || @conventions[name] || {}
        annotation = @annotations.fetch(slug, {})[name] || {}
        row = base.merge(annotation)
        if @framework.key?(name) && annotation['domain'] && annotation['domain'] != base['domain']
          raise Error, "#{slug}/#{name}: script annotation cannot replace framework domain"
        end
        if row.empty?
          # Explicit fallback contract: only script-declared var_lxc_* names.
          raise Error, "#{slug}: unclassified override #{name}; add an annotation or metadata_only entry" unless name.start_with?('var_lxc_') && assigns.key?(name)
          row = {'label' => name, 'help' => nil, 'domain' => {'kind' => 'string'}, 'evidence' => []}
        end
        assignment = assigns[name]&.first
        default = row['default'] || {'kind' => 'none'}
        citations = (base.fetch('evidence', []) + annotation.fetch('evidence', [])).uniq.map { |e| evidence(e) }
        if assignment
          if assigns[name].size != 1
            raise Error, "#{slug}/#{name}: multiple self-default assignments; cannot choose silently"
          end
          default = {'kind' => assignment['default_is_literal'] ? 'literal' : 'expression', 'operator' => assignment.fetch('default_operator')}
          default['value'] = if assignment['default_is_literal']
            assignment.fetch('default_value')
          else
            # Preserve the exact unevaluated assignment, not an invented value.
            @loader.asts.fetch(slug).fetch('source_lines').fetch(assignment.fetch('line') - 1).strip
          end
          citations << {'file' => "scripts/lxc/#{slug}.sh", 'line' => assignment.fetch('line')}
        end
        Domain.check!(row['domain'], "#{slug}/#{name}")
        validate_default!(default, row['domain'], "#{slug}/#{name}")
        result = {'name' => name, 'origin' => assignment ? 'script' : 'framework', 'label' => row.fetch('label'),
                  'help' => row['help'], 'sensitive' => row.fetch('sensitive', false), 'default' => default,
                  'empty_semantics' => default['operator'] == ':-' ? 'uses_default' : 'empty_allowed',
                  'domain' => row.fetch('domain'), 'evidence' => citations.uniq}
        result['rules'] = row['rules'] if row['rules']
        result
      end
    end
  end

  module Schemas
    def self.object(properties, required = properties.keys)
      {'type' => 'object', 'properties' => properties, 'required' => required, 'additionalProperties' => false}
    end

    def self.all
      string = {'type' => 'string'}
      nullable = {'type' => ['string', 'null']}
      digest = {'type' => 'string', 'pattern' => '^[a-f0-9]{64}$'}
      evidence = object({'file' => string, 'line' => {'type' => 'integer', 'minimum' => 1}})
      default = object({'kind' => {'enum' => %w[literal expression host_derived none]}, 'value' => string,
                        'operator' => {'enum' => %w[:- -]}}, ['kind'])
      default['allOf'] = [{'if' => {'properties' => {'kind' => {'enum' => %w[literal expression]}}}, 'then' => {'required' => ['value']}}]
      domain = object({'kind' => {'enum' => Domain::KINDS}, 'values' => {'type' => 'array', 'items' => string, 'minItems' => 1},
                       'min' => {'type' => 'integer'}, 'max' => {'type' => 'integer'}, 'pattern' => string,
                       'suggestions' => {'type' => 'array', 'items' => string}, 'allow_empty' => {'type' => 'boolean'},
                       'max_length' => {'type' => 'integer', 'minimum' => 1}, 'format' => {'enum' => Domain::FORMATS}}, ['kind'])
      domain['allOf'] = [{'if' => {'properties' => {'kind' => {'const' => 'enum'}}}, 'then' => {'required' => ['values']}}]
      rule = object({'kind' => string, 'message' => string, 'variables' => {'type' => 'array', 'items' => string}}, %w[kind message])
      variable = object({'name' => {'type' => 'string', 'pattern' => '^var_[a-z0-9_]+$'},
                         'origin' => {'enum' => %w[script framework]}, 'label' => string, 'help' => nullable,
                         'sensitive' => {'type' => 'boolean'}, 'default' => default,
                         'empty_semantics' => {'enum' => %w[uses_default empty_allowed]}, 'domain' => domain,
                         'rules' => {'type' => 'array', 'items' => rule},
                         'evidence' => {'type' => 'array', 'items' => evidence, 'minItems' => 1}},
                        %w[name origin label help sensitive default empty_semantics domain evidence])
      fields = {'id' => {'type' => 'string', 'pattern' => '^lxc/[a-z0-9._-]+$'}, 'type' => {'const' => 'lxc'},
                'slug' => string, 'title' => string, 'description' => string,
                'tags' => {'type' => 'array', 'items' => string, 'uniqueItems' => true},
                'cpu' => {'type' => ['integer', 'null']}, 'ram' => {'type' => ['integer', 'null']},
                'disk' => {'type' => ['integer', 'null']}, 'port' => {'type' => ['integer', 'string', 'null']},
                'flags' => {'type' => 'object', 'additionalProperties' => {'type' => 'boolean'}}, 'url' => string}
      detail = fields.merge('schema_version' => {'const' => 1}, 'notes_markdown' => string,
                            'links' => object({'repo' => nullable, 'site' => nullable}), 'execution_context' => {'const' => 'run as root on the Proxmox host'},
                            'variables' => {'type' => 'array', 'items' => variable},
                            'source' => object({'path' => string, 'artifact_path' => string, 'sha256' => digest}))
      manifest = object({'schema_version' => {'const' => 1}, 'revision' => {'type' => 'string', 'pattern' => '^[a-f0-9]{16}$'},
                         'generated_at' => {'type' => 'string', 'format' => 'date-time'},
                         'counts' => object({'scripts' => {'type' => 'integer', 'minimum' => 0}, 'lxc' => {'type' => 'integer', 'minimum' => 0},
                                             'tags' => {'type' => 'integer', 'minimum' => 0}}),
                         'artifacts' => {'type' => 'array', 'items' => object({'path' => string, 'sha256' => digest})},
                         'mirrors' => {'type' => 'object', 'additionalProperties' => object({'url' => string})}, 'site_url' => string})
      schemas = {'manifest' => manifest,
                 'index' => object({'schema_version' => {'const' => 1}, 'scripts' => {'type' => 'array', 'items' => object(fields)}}),
                 'tags' => {'type' => 'object', 'additionalProperties' => {'type' => 'integer', 'minimum' => 1}},
                 'script' => object(detail)}
      schemas.transform_values { |schema| {'$schema' => 'http://json-schema.org/draft-07/schema#'}.merge(schema) }
    end
  end

  class Writer
    def initialize(loader, out_dir, site_url)
      @loader, @out_dir, @site_url = loader, File.expand_path(out_dir), site_url.sub(%r{/+\z}, '')
      raise Error, 'site URL must be an absolute http(s) URL without query/fragment' unless %r{\Ahttps?://[^/?#\s]+(?:/[^?#\s]*)?\z}.match?(@site_url)
    end

    def json(value)
      JSON.pretty_generate(value) + "\n"
    end

    def run
      descriptors = DescriptorBuilder.new(@loader)
      payload, tags, index = {}, Hash.new(0), []
      @loader.scripts.each do |script|
        slug = script.fetch('slug')
        frontmatter, body = @loader.documents.fetch(slug)
        entry = {'id' => "lxc/#{slug}", 'type' => 'lxc', 'slug' => slug, 'title' => script.fetch('title'),
                 'description' => body.gsub(/^\#.*$/, '').strip.split(/\n\n+/).first.to_s.gsub(/\s+/, ' '),
                 'tags' => script.fetch('tags').uniq.sort, 'cpu' => script['cpu'], 'ram' => script['ram'],
                 'disk' => script['disk'], 'port' => script['port'],
                 'flags' => script.select { |key, _| key.start_with?('has_') }.sort.to_h,
                 'url' => @site_url + script.fetch('page')}
        entry['tags'].each { |tag| tags[tag] += 1 }
        index << entry
        source = @loader.sources.fetch(slug)
        source_path = "source/lxc/#{slug}.sh"
        notes = [frontmatter['note'], body].compact.reject(&:empty?).join("\n\n")
        detail = entry.merge('schema_version' => 1, 'notes_markdown' => notes,
                             'links' => {'repo' => frontmatter['repo'], 'site' => frontmatter['site']},
                             'execution_context' => 'run as root on the Proxmox host',
                             'variables' => descriptors.build(script),
                             'source' => {'path' => "scripts/lxc/#{slug}.sh", 'artifact_path' => source_path,
                                          'sha256' => Digest::SHA256.hexdigest(source)})
        payload["scripts/lxc/#{slug}.json"] = json(detail)
        payload[source_path] = source
      end
      payload['index.json'] = json({'schema_version' => 1, 'scripts' => index})
      payload['tags.json'] = json(tags.sort.to_h)
      schemas = Schemas.all.to_h { |name, schema| ["schema/#{name}.json", json(schema)] }
      # Revision is a digest of sorted logical paths and hashes, before inserting
      # the revision in public URLs. Details use revision-relative source paths,
      # so there is no content-hash/URL circular dependency.
      hashes = payload.merge(schemas).sort.to_h.transform_values { |bytes| Digest::SHA256.hexdigest(bytes) }
      revision = Digest::SHA256.hexdigest(JSON.generate(hashes))[0, 16]
      files = payload.to_h { |path, bytes| ["#{revision}/#{path}", bytes] }.merge(schemas)
      manifest = {'schema_version' => 1, 'revision' => revision, 'generated_at' => Time.now.utc.iso8601,
                  'counts' => {'scripts' => index.size, 'lxc' => index.size, 'tags' => tags.size},
                  'artifacts' => files.sort.map { |path, bytes| {'path' => "agent/v1/#{path}", 'sha256' => Digest::SHA256.hexdigest(bytes)} },
                  'mirrors' => @loader.mirrors.sort.to_h, 'site_url' => @site_url}
      # Complete validation and serialization before writing any published file.
      files['manifest.json'] = json(manifest)
      files.sort_by { |path, _| [path == 'manifest.json' ? 1 : 0, path] }.each do |path, bytes|
        dest = File.join(@out_dir, 'agent/v1', path)
        FileUtils.mkdir_p(File.dirname(dest))
        File.binwrite(dest, bytes)
      end
      manifest
    end
  end

  def self.generate(root:, out_dir:, site_url:)
    Writer.new(Loader.new(root), out_dir, site_url).run
  end

  def self.cli(args)
    root = File.expand_path('..', __dir__)
    site_url = YAML.safe_load(File.read(File.join(root, '_config.yml'))).fetch('url')
    parser = OptionParser.new { |o| o.banner = 'Usage: ruby tools/agent-artifacts.rb <out_dir> [--site-url URL]'; o.on('--site-url URL') { |v| site_url = v } }
    parser.parse!(args)
    raise Error, parser.to_s unless args.size == 1
    result = generate(root: root, out_dir: args.first, site_url: site_url)
    puts "Agent artifacts: #{result['counts']['lxc']} LXC scripts, revision #{result['revision']}"
  rescue Error, KeyError, Errno::ENOENT, JSON::ParserError, Psych::Exception, OptionParser::ParseError => e
    warn "agent-artifacts: #{e.message}"
    return 1
  end
end

exit(AgentArtifacts.cli(ARGV) || 0) if $PROGRAM_NAME == __FILE__
