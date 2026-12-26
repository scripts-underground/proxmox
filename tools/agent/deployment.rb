require_relative 'deployment_schema'
require 'uri'

module AgentArtifacts
  # Shared byte-span ownership for compatibility and observed effects. This is
  # source evidence, not a call graph or evidence that a branch actually ran.
  module HookCommands
    HOOKS = {
      'install_script' => %w[guest install], 'update_script' => %w[guest update],
      'uninstall_script' => %w[guest uninstall], 'pre_build_script' => %w[host install],
      'post_build_script' => %w[host install], 'post_install_script' => %w[host install]
    }.freeze
    PACKAGES = {'apt' => 'apt', 'apt-get' => 'apt', 'apk' => 'apk', 'dnf' => 'dnf', 'yum' => 'dnf',
                'zypper' => 'zypper', 'pacman' => 'pacman', 'emerge' => 'emerge',
                'npm' => 'npm', 'pnpm' => 'pnpm', 'yarn' => 'yarn', 'pip' => 'pip', 'pip3' => 'pip'}.freeze

    def self.owner(ast, first, last = first, hooks_only: false)
      ast.fetch('functions').select { |f| (!hooks_only || HOOKS.key?(f['name'])) && first >= f['start_line'] && last <= f['end_line'] }
         .min_by { |f| f['end_line'] - f['start_line'] }
    end

    def self.each(ast)
      ast.fetch('tokens').each do |token|
        next unless %w[command function-call].include?(token['kind']) && token['start_line'] == token['end_line']
        hook = owner(ast, token['start_line'], token['end_line'], hooks_only: true)
        next unless hook
        line = ast.fetch('source_lines').fetch(token['start_line'] - 1)
        command = line.byteslice(token['start_col'] - 1, token['end_col'] - token['start_col'])
        yield token, command, hook, owner(ast, token['start_line'], token['end_line'])
      end
    end

    # @ can fan out even in double quotes; quoted * joins into one word.
    # Match the expansion prefix so modifiers such as ${array[@]:1} stay opaque.
    def self.multiword_expansion?(text, position, quote)
      /\G\$(?:@|\{@|\{!?[A-Za-z_][A-Za-z0-9_]*\[@\])/.match?(text, position) ||
        (!quote && /\G\$(?:\*|\{\*|\{!?[A-Za-z_][A-Za-z0-9_]*\[\*\])/.match?(text, position))
    end

    # Conservative single-line word decoding. Never evaluates shell, expands a
    # variable, joins continuations or interprets an inner shell. Unsupported
    # substitutions/arrays remain ONE opaque symbolic tail instead of fake argv.
    def self.arguments(text)
      result = []
      position = 0
      while position < text.size
        position += 1 while position < text.size && text[position].match?(/[ \t]/)
        break if position == text.size || text[position].match?(/[;&|<>#)\n]/)
        break if /\A\d+[<>]/.match?(text[position..])
        start = position
        quote = nil
        value = +''
        symbolic = false
        opaque = false
        while position < text.size
          char = text[position]
          break if !quote && char.match?(/[ \t;&|<>\n)]/)
          if char == "'" && quote != '"'
            quote = quote == "'" ? nil : "'"
          elsif char == '"' && quote != "'"
            quote = quote == '"' ? nil : '"'
          elsif char == '\\' && quote != "'"
            position += 1
            if position >= text.size
              opaque = true
              break
            end
            escaped = text[position]
            value << '\\' if quote == '"' && !['$', '`', '"', '\\'].include?(escaped)
            value << escaped
          else
            symbolic = true if quote != "'" && (char.match?(/[$`]/) || (!quote && char.match?(/[~*?\[{}]/)))
            if quote != "'" && (char == '`' || (!quote && char == '(') ||
                (char == '$' && (['(', "'"].include?(text[position + 1]) || multiword_expansion?(text, position, quote))))
              opaque = true
              break
            end
            value << char
          end
          position += 1
        end
        if opaque || quote
          result << {'kind' => 'symbolic', 'value' => text[start..].strip, 'opaque' => true}
          break
        end
        raw = text[start...position]
        break if raw.empty?
        result << {'kind' => symbolic ? 'symbolic' : 'literal', 'value' => symbolic ? raw : value}
      end
      result
    end

    # Bind only the contiguous same-line assignment spans before this command.
    # A non-whitespace gap (another command, control operator, etc.) ends the prefix.
    def self.assignment_words(ast, command)
      line_number, column = command.values_at('start_line', 'start_col')
      line = ast.fetch('source_lines').fetch(line_number - 1)
      spans = ast.fetch('tokens').select do |token|
        token['kind'] == 'var-assign' && token['start_line'] == line_number &&
          token['end_line'] == line_number && token['end_col'] <= column
      end
      words = []
      spans.sort_by { |span| span['end_col'] }.reverse_each do |span|
        first, last = span.values_at('start_col', 'end_col')
        next if last > column # Nested within an assignment already consumed.
        break unless /\A[ \t]+\z/.match?(line.byteslice(last - 1, column - last))
        words.concat(arguments(line.byteslice(first - 1, last - first)))
        column = first
      end
      words.reverse
    end
  end

  class DeploymentBuilder
    COVERAGE = {
      'status' => 'partial', 'basis' => 'stored_ast_hook_command_spans',
      'kinds' => %w[runtime_helper_call package_command service_definition user_command],
      'opacity' => [
        'Reachability, guards and nested function invocation are not resolved; condition is unknown.',
        'Only direct command tokens (including AST-recognized $STD wrappers) are classified; arbitrary wrappers and shell payloads remain opaque.',
        'Arguments cover a conservative single-line prefix; continuations and complex substitutions remain unresolved.',
        'Unknown helpers, top-level code, indirect/package-owned services, file writes and template listeners are not an exhaustive inventory.'
      ]
    }.freeze

    def initialize(loader)
      @loader = loader
      @evidence = SourceEvidence.new(loader)
      helper_registry = YAML.safe_load(loader.read('tools/agent/helpers.yml'))
      @reviewed_helper_sources = helper_registry.fetch('reviewed_sources')
      @helpers = helper_registry.fetch('helpers')
      @helper_details = @helpers.to_h do |name, row|
        references = row.fetch('evidence').map { |ref| @evidence.resolve(ref) }
        raise Error, "helper #{name}: no cited definition" unless references.any? { |ref| loader.read(ref['file']).include?("#{name}()") }
        [name, row.merge('evidence' => references)]
      end
    end

    def normalized_path?(path, absolute: true)
      return false unless path.is_a?(String) && !path.empty? && !/[\x00-\x1f\x7f\\$`*?\[\]{}]/.match?(path)
      # Spaces are legal filesystem data, not command separators.
      return true if absolute && path == '/'
      return false if path.start_with?('/') != absolute || path.end_with?('/') || path.include?('//')
      !path.split('/').any? { |part| %w[. ..].include?(part) }
    end

    def repository_path!(path)
      unless normalized_path?(path, absolute: false) && File.file?(File.join(@loader.root, path)) &&
             File.realpath(File.join(@loader.root, path)).start_with?(File.realpath(@loader.root) + '/')
        raise Error, 'deployment: evidence file must exist inside repository'
      end
    end

    def http_path?(path)
      return false unless path.is_a?(String) && path.start_with?('/') && !/[\s?#]/.match?(path)
      return false if /%(?![0-9a-fA-F]{2})/.match?(path)
      decoded = URI::DEFAULT_PARSER.unescape(path)
      decoded == '/' || normalized_path?(decoded)
    end

    def local_evidence(ref)
      repository_path!(ref.fetch('file'))
      first, last = ref.values_at('start_line', 'end_line')
      lines = @loader.lines(ref['file'])
      unless first.is_a?(Integer) && last.is_a?(Integer) && first.positive? && last >= first && last <= lines.size
        raise Error, 'deployment: evidence range does not exist'
      end
      sha = Digest::SHA256.hexdigest(lines[(first - 1)..(last - 1)].join)
      ref.merge('sha256' => sha, 'review_status' => ref['sha256'] == sha ? 'current' : 'needs_review')
    end

    # Legacy application is an identity in the same namespace, never a fallback
    # for an undeclared name. Validate the whole list, including unused entries.
    def upstream_identities(reviewed)
      identities = {}
      identities['application'] = reviewed['application'] if reviewed.key?('application')
      reviewed.fetch('upstreams', []).each do |identity|
        name = identity.fetch('name')
        raise Error, 'deployment/reviewed_against: duplicate upstream name' if identities.key?(name)
        identities[name] = identity
      end
      identities
    end

    def upstream_citation_url(upstream, ref)
      path = ref.fetch('file').split('/').map { |segment| URI::RFC2396_PARSER.escape(segment, /[^A-Za-z0-9._~-]/) }.join('/')
      "#{upstream['repo']}/blob/#{upstream['commit']}/#{path}#L#{ref['start_line']}-L#{ref['end_line']}"
    end

    def evidence_map(authored)
      upstreams = upstream_identities(authored.fetch('reviewed_against'))
      authored.fetch('evidence').to_h do |id, value|
        references = (value.is_a?(Array) ? value : [value]).map do |ref|
          if ref['repository']
            upstream = upstreams.fetch(ref['repository']) { raise Error, 'deployment: unknown upstream name in evidence reference; declare a pinned upstream identity' }
            repository_path = ref['file']
            unless normalized_path?(repository_path, absolute: false) && ref['end_line'] >= ref['start_line']
              raise Error, 'deployment: invalid upstream evidence path/range'
            end
            ref.merge('repo' => upstream['repo'], 'commit' => upstream['commit'],
                      'url' => upstream_citation_url(upstream, ref),
                      'review_status' => 'pinned_source_review_only')
          else
            raise Error, 'deployment: local evidence requires reviewed sha256' unless ref['sha256']
            local_evidence(ref)
          end
        end
        [id, references]
      end
    end

    def walk(value, &block)
      if value.is_a?(Hash)
        yield value
        value.each_value { |v| walk(v, &block) }
      elsif value.is_a?(Array)
        value.each { |v| walk(v, &block) }
      end
    end

    def validate_authored!(authored, script, variables)
      DeploymentSchema.validate!(authored, DeploymentSchema.authored)
      slug = script.fetch('slug')
      ast = @loader.asts.fetch(slug)
      evidence = evidence_map(authored)
      %w[effects listeners verification persistence].each do |section|
        ids = authored.fetch(section, []).map { |row| row['id'] }
        raise Error, "deployment/#{section}: duplicate IDs" unless ids.uniq == ids
      end
      walk(authored.reject { |k, _| k == 'evidence' }) do |row|
        if row['evidence']
          raise Error, 'deployment: unknown evidence reference' unless (row['evidence'] - evidence.keys).empty?
        end
        if row['hook']
          owner = ast.fetch('functions').find { |f| f['name'] == row['hook'] && HookCommands::HOOKS.key?(f['name']) }
          raise Error, 'deployment: unknown hook' unless owner
          raise Error, 'deployment: hook context/phase conflict' unless [row['context'], row['phase']] == HookCommands::HOOKS.fetch(row['hook'])
        end
      end
      listeners = authored.fetch('listeners', [])
      raise Error, 'deployment: multiple primary listeners' if listeners.count { |l| l['primary'] } > 1
      listeners.each do |listener|
        frontmatter_port = @loader.documents.fetch(slug)[0]['port']
        if listener['primary'] && [script['port'], frontmatter_port].any? { |port| listener['port_default'].to_s != port.to_s }
          raise Error, 'deployment: primary port differs from frontmatter port'
        end
        config = listener['configuration']
        raise Error, 'deployment: configuration path must be absolute normalized' if config && !normalized_path?(config['file'])
      end
      authored.fetch('verification', []).each do |probe|
        if probe['kind'] == 'http_get'
          path = probe['path']
          unless http_path?(path)
            raise Error, 'deployment: HTTP path must be normalized relative to listener, without query/credentials'
          end
          raise Error, 'deployment: unknown listener reference' unless listeners.any? { |l| l['id'] == probe['listener'] && %w[http https].include?(l['protocol']) }
          config = listeners.find { |l| l['id'] == probe['listener'] }['configuration']
          if probe['path_prefix_from'] && (!config || config['prefix_key'] != probe['path_prefix_from'])
            raise Error, 'deployment: undeclared HTTP prefix input'
          end
        else
          # An absent AST service inventory cannot disprove package-owned units.
          # When the cited range defines a unit, its name must agree.
          refs = probe['evidence'].flat_map { |id| evidence.fetch(id) }.reject { |e| e['repository'] }
          services = observed_services(slug).select { |s| argument(s['name'])['kind'] == 'literal' && s['evidence'].any? { |e| refs.any? { |r| r['file'] == e['file'] && e['start_line'].between?(r['start_line'], r['end_line']) } } }
          if !services.empty? && services.none? { |s| s['name'] == probe['unit'] && s['manager'] == probe['manager'] }
            raise Error, 'deployment: service differs from cited AST definition'
          end
        end
      end
      roots = authored.fetch('persistence', [])
      roots.each do |root|
        path = root['path']
        raise Error, 'deployment: persistence path must be absolute normalized' unless normalized_path?(path['default'])
        if path['install_input'] && !variables.any? { |v| v['name'] == path['install_input'] }
          raise Error, 'deployment: unknown install input'
        end
        if path['fallback_root'] || path['fallback_relative']
          base = roots.find { |r| r['id'] == path['fallback_root'] && r['id'] != root['id'] }
          unless base && normalized_path?(path['fallback_relative'], absolute: false) && path['default'] == "#{base['path']['default']}/#{path['fallback_relative']}"
            raise Error, 'deployment: invalid fallback path reference'
          end
        end
      end
      %w[backup cleanup].each do |key|
        next unless authored[key]
        refs = authored[key][key == 'backup' ? 'include' : 'preserve']
        raise Error, 'deployment: unknown persistence reference' unless (refs - roots.map { |r| r['id'] }).empty?
      end
      if authored['notes_ref'] && authored['notes_ref'] != "/lxc/#{slug}/"
        raise Error, 'deployment: notes_ref must reference this script'
      end
      evidence
    end

    def fact_base(slug, line, last = line)
      ast = @loader.asts.fetch(slug)
      hook = HookCommands.owner(ast, line, last, hooks_only: true)
      enclosing = HookCommands.owner(ast, line, last)
      context, phase = hook ? HookCommands::HOOKS.fetch(hook['name']) : %w[unknown unknown]
      {'origin' => 'observed', 'context' => context, 'phase' => phase,
       'hook' => hook ? hook['name'] : nil, 'enclosing_function' => enclosing ? enclosing['name'] : nil,
       'condition' => 'unknown', 'evidence' => [{'file' => "scripts/lxc/#{slug}.sh", 'start_line' => line, 'end_line' => last,
                                               'sha256' => Digest::SHA256.hexdigest(@loader.lines("scripts/lxc/#{slug}.sh")[(line - 1)..(last - 1)].join)}]}
    end

    def heredoc_destination(ast, heredoc, tokens)
      line, column, op = heredoc.fetch('op').values_at('line', 'col', 'kind')
      return if heredoc['code'] || tokens.any? { |t| %w[cmd-subst proc-subst keyword].include?(t['kind']) }

      # Only associate an unambiguous same-line output redirect with this
      # heredoc. Other shell forms keep script-inventory precision.
      operators = tokens.select { |t| t['kind'] == 'operator' }
      boundary = operators.index { |t| t['start_col'] > column && %w[; && || & &!].include?(t['op']) }
      operators = operators.take(boundary) if boundary
      return unless operators.size == 2
      redirect = operators.find { |t| %w[> >> >| &> &>>].include?(t['op']) }
      return unless redirect && operators.any? { |t| t['start_col'] == column && t['op'] == op }

      source = ast.fetch('source_lines').fetch(line - 1)
      # Paths with other characters are not parsed; those keep inventory precision.
      return unless source.ascii_only?

      prefix = source.byteslice(0, redirect.fetch('start_col') - 1)
      return if prefix.match?(/(?:\A|[ \t])(?:0|[2-9]|[0-9]{2,})\z/) # Not stdout.

      word = HookCommands.arguments(source.byteslice(redirect.fetch('end_col') - 1..)).first
      return unless word && !word['opaque']

      # The inventory's symbolic paths are unevaluated, without outer quotes.
      value = word.fetch('value')
      word['kind'] == 'literal' ? value : value.sub(/\A"([^"\\]+)"\z/, '\1')
    end

    def observed_services(slug)
      ast = @loader.asts.fetch(slug)
      tokens_by_line = ast.fetch('tokens').group_by { |t| t['start_line'] }
      %w[systemd openrc].flat_map do |manager|
        ast.fetch("#{manager}_services", []).map do |service|
          # Without an exact destination match, cite the whole script with
          # unknown context. Never copy the heuristic required boolean.
          heredoc = ast.fetch('heredocs', []).find do |h|
            tokens = tokens_by_line.fetch(h.fetch('op').fetch('line'), [])
            heredoc_destination(ast, h, tokens) == service.fetch('path')
          end
          first, last = heredoc ? [heredoc['op']['line'], heredoc['marker_end']['line']] : [1, ast['source_lines'].size]
          fact_base(slug, first, last).merge('kind' => 'service_definition', 'manager' => manager,
            'name' => service['name'], 'path' => argument(service['path']), 'user' => argument(service['user']),
            'args' => [], 'evidence_precision' => heredoc ? 'heredoc' : 'script_inventory')
        end
      end
    end

    def argument(value)
      {'kind' => /[$`*?{}]/.match?(value.to_s) ? 'symbolic' : 'literal', 'value' => value.to_s}
    end

    def observed(slug)
      ast = @loader.asts.fetch(slug)
      items = []
      unknown_helpers = []
      HookCommands.each(ast) do |token, command, _, _|
        kind = if @helpers.key?(command)
          'runtime_helper_call'
        elsif HookCommands::PACKAGES.key?(command)
          'package_command'
        elsif %w[useradd adduser usermod userdel deluser groupadd addgroup groupmod groupdel delgroup].include?(command)
          'user_command'
        end
        unknown_helpers << command if !kind && command.match?(/\A(?:setup_|fetch_and_deploy_|clone_and_deploy_)/)
        next unless kind
        line = ast['source_lines'][token['start_line'] - 1]
        args = HookCommands.arguments(line.byteslice(token['end_col'] - 1..))
        fact = fact_base(slug, token['start_line']).merge('kind' => kind, 'command' => command, 'args' => args)
        if kind == 'runtime_helper_call'
          fact['helper_ref'] = "framework/lxc.json#/helpers/#{command}"
          # Only same-line literal/symbolic prefix assignments are bound. Shell
          # variables set earlier, branches and ambient env stay unresolved.
          fact['inputs'] = HookCommands.assignment_words(ast, token).filter_map do |word|
            match = /\A([A-Za-z_][A-Za-z0-9_]*)=(.*)\z/m.match(word['value'])
            next unless match && @helpers[command].fetch('inputs', []).include?(match[1])
            [match[1], word.merge('value' => match[2])]
          end.to_h
        end
        items << fact
      end
      items.concat(observed_services(slug))
      items.each_with_index { |item, i| item['id'] = "observed-#{i + 1}" }
      [items, COVERAGE.merge('unexpanded_helpers' => unknown_helpers.uniq.sort)]
    end

    def framework
      source = YAML.safe_load(@loader.read('tools/agent/framework-lxc.yml'))
      reviewed = source.delete('reviewed_sources').merge(@reviewed_helper_sources)
      source['effects'].each { |e| e['evidence'] = e.fetch('evidence').map { |ref| @evidence.resolve(ref) } }
      source['helpers'] = @helper_details
      source['source_hashes'] = %w[misc/bootstrap/lxc misc/build.func misc/bundle.func misc/core.func misc/install.func misc/tools.func misc/github.func misc/error_handler.func].to_h do |path|
        [path, Digest::SHA256.hexdigest(@loader.read(path))]
      end
      # The option expression is evidence, not an evaluated target-host value.
      option = @loader.lines('misc/build.func').each_with_index.find { |line, _| line.match?(/^\s*-onboot\s+/) }
      raise Error, 'framework: missing onboot option evidence' unless option
      source['onboot'] = {'option_expression' => option[0].strip, 'evidence' => [{'file' => 'misc/build.func', 'line' => option[1] + 1}],
                          'summary' => 'Creation uses the cited onboot value; var_onboot controls it only where supported by this framework. Immediate start for installation is separate.'}
      onboot_input = @loader.lines('misc/build.func').each_with_index.find { |line, _| line.match?(/^\s*ONBOOT=\$\{var_onboot:-"1"\}/) }
      if option[0].strip == '-onboot $ONBOOT' && onboot_input
        source['onboot'].merge!('input' => 'var_onboot', 'default' => '1',
          'summary' => 'var_onboot defaults to 1 (start when the Proxmox host boots); 0 disables autostart. The framework still explicitly starts the CT for installation.')
        source['onboot']['evidence'] << {'file' => 'misc/build.func', 'line' => onboot_input[1] + 1}
      elsif option[0].strip == '-onboot 1'
        source['onboot']['summary'] = 'Creation currently always sets onboot=1 (start when the Proxmox host boots). Immediate start for installation is separate.'
      end
      reviewed.each do |file, sha|
        unless source['source_hashes'].key?(file) && sha.is_a?(String) && /\A[a-f0-9]{64}\z/.match?(sha)
          raise Error, "framework: invalid reviewed source fingerprint for #{file}"
        end
      end
      source['review_status'] = reviewed.all? { |file, sha| source['source_hashes'][file] == sha } ? 'current' : 'needs_review'
      source
    end

    def publish_section?(section, items, authored)
      section == 'effects' || !items.empty? || (section == 'verification' && authored&.key?('first_run'))
    end

    # Small summary in the normal detail; arrays are in independently hashed
    # section artifacts. Consumers page items losslessly, not serialized JSON.
    def build(script, variables)
      slug = script.fetch('slug')
      frontmatter = @loader.documents.fetch(slug)[0]
      authored = frontmatter['deployment']
      evidence = frontmatter.key?('deployment') ? validate_authored!(authored, script, variables) : {}
      observed_items, coverage = observed(slug)
      status = if !authored
        'not_authored'
      elsif evidence.values.flatten.any? { |e| e['review_status'] == 'needs_review' }
        'needs_review'
      else
        'current'
      end
      summary = {'authored' => {'status' => status},
                 'observed' => {'status' => 'partial', 'counts' => observed_items.group_by { |i| i['kind'] }.transform_values(&:size)},
                 'framework' => {'artifact_path' => 'framework/lxc.json'}, 'sections' => {}, 'conflicts' => []}
      if authored
        summary['authored']['reviewed_against'] = authored['reviewed_against']
        summary['authored']['runtimes'] = authored.fetch('effects', []).filter_map { |e| e['runtime'] }
        summary['authored']['warnings'] = ['Source-reviewed guidance, not a fresh deployment proof; effective settings and selected release require local inspection.']
        summary['authored']['warnings'] << 'Participating local source changed; authored guidance needs review.' if status == 'needs_review'
      end
      sections = {}
      %w[effects verification persistence].each do |section|
        items = (authored || {}).fetch(section, []).map { |item| item.merge('origin' => 'authored') }
        items += observed_items if section == 'effects'
        next unless publish_section?(section, items, authored)
        document = {'schema_version' => 1, 'section' => section, 'items' => items, 'evidence' => evidence, 'authored_status' => status}
        document['coverage'] = coverage if section == 'effects'
        extras = {'effects' => %w[listeners unknowns notes_ref reviewed_against], 'verification' => %w[first_run unknowns notes_ref],
                  'persistence' => %w[backup cleanup unknowns notes_ref]}.fetch(section)
        extras.each { |key| document[key] = authored[key] if authored && authored.key?(key) }
        path = "deployment/lxc/#{slug}/#{section}.json"
        sections[path] = document
        summary['sections'][section] = {'artifact_path' => path, 'total' => items.size}
      end
      [summary, sections]
    end
  end
end
