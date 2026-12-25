#!/usr/bin/env ruby
# Public, read-only LXC contract. No shell evaluation and no network access.
require 'json'
require 'yaml'
require 'digest'
require 'fileutils'
require 'tempfile'
require 'time'
require 'optparse'
require 'uri'
require 'ipaddr'
require 'strscan'
require 'set'
require_relative 'catalogue-tags'
require_relative 'publication-repository'
require_relative 'agent/evidence'
require_relative 'agent/deployment'

module AgentArtifacts
  class Error < StandardError; end

  module Publication
    CONTRACT = JSON.parse(File.read(File.join(__dir__, 'agent/contract/publication.json')))
    SLUG = /\A(?:#{CONTRACT.fetch('slug_pattern')})\z/

    def self.expected_paths(contract, slugs, sections_by_slug)
      paths = Set.new(contract.fetch('required'))
      contract.fetch('schemas').each { |name| paths << contract.fetch('schema_path').sub('{name}', name) }
      slugs.each do |slug|
        contract.fetch('per_script_required').each { |path| paths << path.sub('{slug}', slug) }
        optional = contract.fetch('per_script_optional_sections') & sections_by_slug.fetch(slug, [])
        optional.each { |section| paths << contract.fetch('section_path').sub('{slug}', slug).sub('{section}', section) }
      end
      paths
    end

    def self.check_inventory!(paths, index, sections_by_slug)
      expected = expected_paths(CONTRACT, index.map { |entry| entry.fetch('slug') }, sections_by_slug)
      actual = paths.to_set
      return if actual == expected

      raise Error, "publication inventory mismatch: missing #{(expected - actual).sort.inspect}; extra #{(actual - expected).sort.inspect}"
    end
  end

  # Load all inputs once. AST source identity prevents publishing stale defaults.
  class Loader
    attr_reader :root, :scripts, :registry, :mirrors, :documents, :asts, :sources, :tag_registry

    def initialize(root)
      @root = root
      @text, @lines = {}, {}
      @scripts = JSON.parse(read('scripts.json')).fetch('scripts').select { |s| s['type'] == 'lxc' }.sort_by { |s| s.fetch('slug') }
      raise Error, 'duplicate LXC slug in scripts.json' unless @scripts.map { |s| s['slug'] }.uniq.size == @scripts.size
      @registry = YAML.safe_load(read('tools/agent/lxc-variables.yml'))
      @tag_registry = CatalogueTags.load(root)
      @mirrors = AgentArtifacts.published_mirrors(root)
      @documents, @asts, @sources = {}, {}, {}
      @scripts.each do |script|
        slug = script.fetch('slug')
        raise Error, "invalid LXC slug #{slug.inspect}" unless Publication::SLUG.match?(slug)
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

    # Top-level assignment columns are one-based byte positions from the shell
    # parser, with an exclusive end. Recipe token coordinates are separate.
    def assignment_source(slug, assignment)
      first, last, start_col, end_col = assignment.values_at('line', 'end_line', 'start_col', 'end_col')
      lines = asts.fetch(slug).fetch('source_lines')
      return lines.fetch(first - 1).byteslice(start_col - 1, end_col - start_col) if first == last

      [lines.fetch(first - 1).byteslice(start_col - 1..), *lines[first...(last - 1)],
       lines.fetch(last - 1).byteslice(0, end_col - 1)].join("\n")
    end
  end

  # Website commands and agent artifacts both take their script URLs from here.
  def self.published_mirrors(root, env: ENV)
    enabled_mirrors(YAML.safe_load(File.read(File.join(root, '_data/mirrors.yml'))), PublicationRepository.resolve(root, env: env))
  end

  # Pages show one command; it uses the first enabled mirror.
  def self.scripts_base(root, env: ENV)
    published_mirrors(root, env: env).values.first.fetch('url')
  end

  def self.enabled_mirrors(mirrors, repository)
    mirrors.reject { |_, m| m['enabled'] == false }.to_h do |name, mirror|
      [name, {'url' => mirror_base(name, mirror['url'], repository)}]
    end
  end

  def self.mirror_base(name, value, repository)
    error = "mirror #{name.inspect}: expected an absolute HTTPS base URL without credentials, query or fragment"
    raise Error, error unless value.is_a?(String)
    base = PublicationRepository.expand(value, repository)
    uri, path = http_base(base, error, https_only: true)
    # Mirror URLs select shell bytes and have a narrower path alphabet.
    raise Error, error unless %r{\A[a-z0-9._~/%-]*\z}i.match?(path)
    # Avoid browser/client normalization changing which script bytes are selected.
    if /%(?![a-f0-9]{2})/i.match?(path) || path.split('/').any? { |p| %w[. ..].include?(p.gsub(/%2e/i, '.')) }
      raise Error, "mirror #{name.inspect}: expected a normalized URL path"
    end
    port = uri.port == 443 ? '' : ":#{uri.port}"
    "https://#{uri.host.downcase}#{port}#{path.sub(%r{/+\z}, '')}"
  end

  def self.http_base(value, error, https_only: false)
    # Require a literal authority before URI can normalize malformed input.
    match = %r{\A(https?)://((?:[a-z0-9._-]+|\[[a-f0-9:.]+\])(?::[0-9]+)?)(/[^?#\\[:space:]\x00-\x1f\x7f\uFEFF]*)?\z}i.match(value) if value.is_a?(String)
    raise Error, error unless match && (!https_only || match[1].casecmp?('https'))

    uri = URI.parse("#{match[1]}://#{match[2]}")
    raise Error, error unless uri.port.between?(1, 65_535)
    host = uri.host.downcase
    if host.start_with?('[')
      raise Error, error unless IPAddr.new(uri.hostname).ipv6?
    elsif /\A(?:[0-9]+|0x[0-9a-f]*)\z/i.match?(host.delete_suffix('.').split('.').last)
      # WHATWG interprets DNS names ending in a number as IPv4 literals.
      raise Error, error unless IPAddr.new(host).ipv4?
    end
    [uri, match[3].to_s]
  rescue URI::Error, IPAddr::Error
    raise Error, error
  end

  # Domain semantics are shared by every descriptor; values always remain strings.
  module Domain
    KINDS = %w[enum integer string git_ref git_repo commit].freeze
    FORMATS = %w[ipv4 ipv4_network absolute_path canonical_absolute_path named_source_list].freeze
    KEYS = %w[kind values min max pattern suggestions allow_empty max_length format unit bounds_scope example].freeze
    PATTERN_ESCAPE = /\\[dDwWnrtfv\\.*+?^$(){}\[\]|\/-]/
    PATTERN_CLASS = /\[\^?(?:#{PATTERN_ESCAPE}|(?!&&)[^\[\]\\])+\]/
    PATTERN_ATOM = /#{PATTERN_CLASS}|#{PATTERN_ESCAPE}|[^(){}\[\]\\^$|?*+]/
    PATTERN_QUANTIFIER = /(?:[*+?]|\{[0-9]+(?:,[0-9]*)?\})\??/

    def self.check_portable_pattern!(pattern, context)
      error = "#{context}: invalid domain pattern"
      raise Error, "#{error}: expected a string" unless pattern.is_a?(String)

      # Whitelist ordinary atoms, groups and quantifiers. Tokenize escapes and
      # simple classes as units so their literal punctuation is not syntax.
      # Ruby's compiler checks range ordering and other remaining syntax.
      tokens = StringScanner.new(pattern)
      groups = []
      can_repeat = false
      until tokens.eos?
        if (opener = tokens.scan(/\((?:\?(?::|[=!]|<[=!]))?/))
          groups << (opener == '(' || opener == '(?:')
          can_repeat = false
        elsif tokens.scan(/\)/)
          raise Error, "#{error}: unmatched closing parenthesis" if groups.empty?
          can_repeat = groups.pop
        elsif tokens.scan(/[\^$|]/)
          can_repeat = false
        elsif can_repeat && tokens.scan(PATTERN_QUANTIFIER)
          can_repeat = false
        elsif tokens.scan(PATTERN_ATOM)
          can_repeat = true
        else
          raise Error, "#{error}: expected portable Ruby/JavaScript syntax"
        end
      end
      Regexp.new(pattern)
    rescue RegexpError => e
      raise Error, "#{error}: #{e.message}"
    end

    def self.check!(domain, context)
      raise Error, "#{context}: descriptor without a domain" unless domain.is_a?(Hash) && KINDS.include?(domain['kind'])
      unknown = domain.keys - KEYS
      raise Error, "#{context}: unknown domain fields #{unknown.join(', ')}" unless unknown.empty?
      raise Error, "#{context}: enum requires string values" if domain['kind'] == 'enum' && (!domain['values'].is_a?(Array) || domain['values'].empty? || !domain['values'].all? { |v| v.is_a?(String) })
      raise Error, "#{context}: unknown domain format" if domain['format'] && !FORMATS.include?(domain['format'])
      %w[min max].each do |key|
        next unless domain.key?(key)
        bound = domain[key]
        unless (bound.is_a?(Integer) && bound.abs <= 9_007_199_254_740_991) || (bound.is_a?(String) && /\A[0-9]+\z/.match?(bound))
          raise Error, "#{context}: #{key} must be an exact JSON integer or decimal string"
        end
      end
      raise Error, "#{context}: max_length must be an integer" if domain.key?('max_length') && !domain['max_length'].is_a?(Integer)
      raise Error, "#{context}: inverted integer bounds" if domain['min'] && domain['max'] && domain['min'].to_i > domain['max'].to_i
      %w[unit example].each { |key| raise Error, "#{context}: #{key} must be a string" if domain.key?(key) && !domain[key].is_a?(String) }
      if domain.key?('bounds_scope') && (!domain['bounds_scope'].is_a?(Hash) || (domain['bounds_scope'].keys - %w[min max]).any? || !domain['bounds_scope'].values.all? { |v| v.is_a?(String) })
        raise Error, "#{context}: invalid bounds_scope"
      end
      raise Error, "#{context}: allow_empty must be boolean" if domain.key?('allow_empty') && ![true, false].include?(domain['allow_empty'])
      check_portable_pattern!(domain['pattern'], context) if domain.key?('pattern')
    end

    def self.ipv4?(value, cidr: false)
      address, prefix, extra = value.split('/', -1)
      return false if extra || (cidr ? prefix.nil? : !prefix.nil?)
      return false unless /\A[0-9]{1,3}(\.[0-9]{1,3}){3}\z/.match?(address)
      return false unless address.split('.').all? { |o| o.to_i <= 255 }
      !cidr || (/\A[0-9]{1,2}\z/.match?(prefix) && prefix.to_i.between?(1, 32))
    end

    def self.ipv4_network?(value)
      return true if value == 'dhcp'
      parts = value.split('-', -1)
      return false unless parts.size.between?(1, 2) && parts.all? { |part| ipv4?(part, cidr: true) }
      return true if parts.size == 1

      first, last = parts.map { |part| part.split('/') }
      start_octets, end_octets = [first, last].map { |address, _| address.split('.') }
      # The installer iterates using Bash arithmetic, which treats leading zeros as octal.
      return false if (start_octets + end_octets).any? { |o| o.length > 1 && o.start_with?('0') }
      first[1].to_i == last[1].to_i && (start_octets.map(&:to_i) <=> end_octets.map(&:to_i)) <= 0
    end

    def self.absolute_path?(value, canonical:)
      value.start_with?('/') && value != '/' && !/[\x00-\x1f\x7f]/.match?(value) && !value.include?('//') &&
        (!canonical || !value.end_with?('/')) && value.split('/').none? { |part| ['.', '..'].include?(part) }
    end

    def self.named_source_list?(value)
      return false if /[\u0000-\u001f\u007f-\u009f]/.match?(value)
      return true if value.strip.empty?

      names = {}
      value.split(',', -1).all? do |pair|
        name, address = pair.split('=', 2).map(&:strip)
        next false unless /\A[A-Za-z0-9_][A-Za-z0-9_.-]*\z/.match?(name) && address && !names.key?(name)
        names[name] = true
        next true if address.start_with?('folder:/') # Existence and permissions are runtime checks.

        match = /\A[A-Za-z0-9_.-]+(?::([0-9]+))?\z/.match(address)
        next false unless match
        port = match[1]&.sub(/\A0+/, '')
        port.nil? || (port.length <= 5 && port.to_i.between?(1, 65_535))
      end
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
        return false unless /\A(0|[1-9][0-9]*)\z/.match?(value)
        return false if domain['min'] && value.to_i < domain['min'].to_i
        return false if domain['max'] && value.to_i > domain['max'].to_i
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
        return false unless ipv4_network?(value)
      when 'absolute_path', 'canonical_absolute_path'
        return false unless absolute_path?(value, canonical: domain['format'] == 'canonical_absolute_path')
      when 'named_source_list'
        return false unless named_source_list?(value)
      end
      true
    end
  end

  class DescriptorBuilder
    def initialize(loader)
      @loader = loader
      @evidence = SourceEvidence.new(loader)
      registry = loader.registry
      raise Error, 'registry must contain framework/conventions/scripts/metadata_only/compatibility' unless registry.keys.sort == %w[compatibility conventions framework metadata_only scripts]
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
      registry.fetch('compatibility').each do |slug, requirements|
        raise Error, "compatibility names unknown script #{slug}" unless loader.asts.key?(slug)
        requirements.each do |r|
          unless (r.keys - %w[kind message os version excluded_os architecture evidence]).empty? && %w[target libc].include?(r['kind']) && r['message'].is_a?(String)
            raise Error, "#{slug}: invalid compatibility requirement"
          end
          raise Error, "#{slug}: missing compatibility evidence" unless r['evidence'].is_a?(Array) && !r['evidence'].empty?
          r['evidence'].each { |e| evidence(e) }
        end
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
            @loader.assignment_source(slug, assignment)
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

    # Direct invocations are negative constraints, not a support allowlist.
    # AST command spans exclude comments, strings and heredoc prose, including
    # the command word following the framework's $STD wrapper.
    def compatibility(script)
      slug = script.fetch('slug')
      ast = @loader.asts.fetch(slug)
      target = %w[os version].to_h do |key|
        assignment = @loader.overrides(slug).select { |a| a['name'] == "var_#{key}" }
        raise Error, "#{slug}: missing literal declared #{key}" unless assignment.size == 1 && assignment[0]['default_is_literal']
        [key, assignment[0].fetch('default_value')]
      end
      managers = []
      HookCommands.each(ast) do |token, command, hook, _|
        next unless hook['name'] == 'install_script' && token['kind'] == 'command'
        manager = {'apt' => 'apt', 'apt-get' => 'apt', 'apk' => 'apk', 'dnf' => 'dnf', 'yum' => 'dnf', 'zypper' => 'zypper', 'pacman' => 'pacman', 'emerge' => 'emerge'}[command]
        next unless manager
        managers << {'manager' => manager, 'command' => command, 'hook' => 'install_script', 'evidence' => [{'file' => "scripts/lxc/#{slug}.sh", 'line' => token['start_line']}]}
      end
      requirements = @loader.registry.fetch('compatibility').fetch(slug, []).map { |r| r.merge('evidence' => r['evidence'].map { |e| evidence(e) }) }
      {'declared_target' => target, 'package_managers' => managers.uniq, 'requirements' => requirements}
    end

    def validate_resources!(script, frontmatter)
      slug = script.fetch('slug')
      %w[cpu ram disk].each do |key|
        assignments = @loader.overrides(slug).select { |a| a['name'] == "var_#{key}" }
        unless assignments.size == 1 && assignments[0]['default_is_literal'] && /\A[0-9]+\z/.match?(assignments[0]['default_value'])
          raise Error, "#{slug}: missing literal resource default var_#{key}"
        end
        value = assignments[0]['default_value'].to_i
        unless frontmatter[key] == value && script[key] == value
          raise Error, "_lxc/#{slug}.md: #{key}=#{frontmatter[key].inspect} (scripts.json #{script[key].inspect}) differs from script default #{value}; regenerate catalogue after fixing metadata"
        end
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
                        'min' => {'type' => ['integer', 'string']}, 'max' => {'type' => ['integer', 'string']}, 'pattern' => string,
                        'unit' => string, 'example' => string, 'bounds_scope' => object({'min' => string, 'max' => string}, []),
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
      compatibility = object({'declared_target' => object({'os' => string, 'version' => string}),
                              'package_managers' => {'type' => 'array', 'items' => object({'manager' => string, 'command' => string, 'hook' => string, 'evidence' => {'type' => 'array', 'items' => evidence}})},
                              'requirements' => {'type' => 'array', 'items' => object({'kind' => string, 'message' => string, 'os' => string, 'version' => string, 'excluded_os' => {'type' => 'array', 'items' => string}, 'architecture' => string, 'evidence' => {'type' => 'array', 'items' => evidence}}, %w[kind message evidence])}})
      detail = fields.merge('schema_version' => {'const' => 1}, 'notes_markdown' => string, 'compatibility' => compatibility,
                             'deployment' => DeploymentSchema.summary,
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
                 'index' => object({'schema_version' => {'const' => 1}, 'tag_aliases' => {'type' => 'object', 'additionalProperties' => {'oneOf' => [string, {'type' => 'array', 'items' => string}]}}, 'scripts' => {'type' => 'array', 'items' => object(fields)}}),
                 'tags' => {'type' => 'object', 'additionalProperties' => {'type' => 'integer', 'minimum' => 1}},
                 'script' => object(detail)}.merge(DeploymentSchema.published)
      schemas.transform_values { |schema| {'$schema' => 'http://json-schema.org/draft-07/schema#'}.merge(schema) }
    end
  end

  class Writer
    def initialize(loader, out_dir, site_url)
      AgentArtifacts.http_base(site_url, 'site URL must be an absolute http(s) URL with a valid port and without credentials, query or fragment')
      @loader, @out_dir, @site_url = loader, File.expand_path(out_dir), site_url.sub(%r{/+\z}, '')
    end

    def json(value)
      JSON.pretty_generate(value) + "\n"
    end

    def publish_bytes(path, bytes)
      dest = File.join(@out_dir, 'agent/v1', path)
      return if File.file?(dest) && File.binread(dest) == bytes.b

      parent = File.dirname(dest)
      FileUtils.mkdir_p(parent)
      Tempfile.create('.agent-artifact-', parent) do |stage|
        raise IOError, "Incomplete artifact write: #{path}" unless File.binwrite(stage.path, bytes) == bytes.bytesize
        stage.chmod(0o644)
        File.rename(stage.path, dest)
      end
    end

    def run
      descriptors = DescriptorBuilder.new(@loader)
      deployments = DeploymentBuilder.new(@loader)
      contracts = Schemas.all
      payload, tags, index = {}, Hash.new(0), []
      sections_by_slug = {}
      payload['framework/lxc.json'] = deployment_json(deployments.framework, contracts.fetch('framework-lxc'), 'framework/lxc.json')
      @loader.scripts.each do |script|
        slug = script.fetch('slug')
        frontmatter, body = @loader.documents.fetch(slug)
        @loader.tag_registry.validate_source(frontmatter.fetch('tags'), "_lxc/#{slug}.md")
        @loader.tag_registry.validate_source(script.fetch('tags'), "scripts.json lxc/#{slug}")
        raise Error, "#{slug}: tags differ from frontmatter; regenerate catalogue" unless frontmatter['tags'].uniq.sort == script['tags'].uniq.sort
        descriptors.validate_resources!(script, frontmatter)
        entry = {'id' => "lxc/#{slug}", 'type' => 'lxc', 'slug' => slug, 'title' => script.fetch('title'),
                  'description' => script.fetch('description'),
                 'tags' => script.fetch('tags').uniq.sort, 'cpu' => script['cpu'], 'ram' => script['ram'],
                 'disk' => script['disk'], 'port' => script['port'],
                 'flags' => script.select { |key, _| key.start_with?('has_') }.sort.to_h,
                 'url' => @site_url + script.fetch('page')}
        entry['tags'].each { |tag| tags[tag] += 1 }
        index << entry
        source = @loader.sources.fetch(slug)
        source_path = "source/lxc/#{slug}.sh"
        notes = [frontmatter['note'], body].compact.reject(&:empty?).join("\n\n")
        variables = descriptors.build(script)
        deployment, sections = deployments.build(script, variables)
        sections_by_slug[slug] = deployment.fetch('sections').keys
        sections.each { |path, document| payload[path] = deployment_json(document, contracts.fetch('deployment-section'), path) }
        detail = entry.merge('schema_version' => 1, 'notes_markdown' => notes, 'deployment' => deployment,
                             'links' => {'repo' => frontmatter['repo'], 'site' => frontmatter['site']},
                             'execution_context' => 'run as root on the Proxmox host',
                             'variables' => variables, 'compatibility' => descriptors.compatibility(script),
                             'source' => {'path' => "scripts/lxc/#{slug}.sh", 'artifact_path' => source_path,
                                          'sha256' => Digest::SHA256.hexdigest(source)})
        path = "scripts/lxc/#{slug}.json"
        payload[path] = script_json(detail, contracts.fetch('script'), path)
        payload[source_path] = source
      end
      payload['index.json'] = json({'schema_version' => 1, 'tag_aliases' => @loader.tag_registry.aliases, 'scripts' => index})
      payload['tags.json'] = json(tags.sort.to_h)
      schemas = contracts.to_h { |name, schema| ["schema/#{name}.json", json(schema)] }
      Publication.check_inventory!(payload.keys + schemas.keys, index, sections_by_slug)
      mirrors = @loader.mirrors.sort.to_h
      revision = content_revision(payload.merge(schemas), mirrors)
      files = payload.merge(schemas).to_h { |path, bytes| ["#{revision}/#{path}", bytes] }
      manifest = {'schema_version' => 1, 'revision' => revision, 'generated_at' => Time.now.utc.iso8601,
                  'counts' => {'scripts' => index.size, 'lxc' => index.size, 'tags' => tags.size},
                  'artifacts' => files.sort.map { |path, bytes| {'path' => "agent/v1/#{path}", 'sha256' => Digest::SHA256.hexdigest(bytes)} },
                  'mirrors' => mirrors, 'site_url' => @site_url}
      # Complete validation and serialization before writing any published file.
      manifest_json = json(manifest)
      # Public schema aliases stay discoverable. Manifests only name the
      # immutable revisioned copies, so alias changes cannot invalidate them.
      files.merge(schemas).sort.each { |path, bytes| publish_bytes(path, bytes) }
      publish_bytes('manifest.json', manifest_json)
      manifest
    end

    private

    # Include the published mirror URLs because they select installer bytes.
    # Exclude manifest timestamps and revision-dependent public paths.
    def content_revision(documents, mirrors)
      hashes = documents.sort.to_h.transform_values { |bytes| Digest::SHA256.hexdigest(bytes) }
      Digest::SHA256.hexdigest(JSON.generate({'artifacts' => hashes, 'mirrors' => mirrors}))[0, 16]
    end

    def script_json(document, contract, path)
      DeploymentSchema.validate!(document, contract, path)
      json(document)
    end

    def deployment_json(document, contract, path)
      DeploymentSchema.validate!(document, contract, path)
      JSON.generate(document) + "\n"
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
  rescue Error, ArgumentError, KeyError, Errno::ENOENT, JSON::ParserError, Psych::Exception, OptionParser::ParseError => e
    warn "agent-artifacts: #{e.message}"
    return 1
  end
end

exit(AgentArtifacts.cli(ARGV) || 0) if $PROGRAM_NAME == __FILE__
