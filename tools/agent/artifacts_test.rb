require 'minitest/autorun'
require 'minitest/mock'
require 'open3'
require 'tmpdir'
require_relative '../agent-artifacts'
require_relative '../catalogue-tags'

class AgentArtifactsTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  FIXTURES = File.join(__dir__, 'fixtures')
  UPSTREAM = %w[scripts-underground proxmox].freeze
  GLOBNOTES_DOCUMENT = YAML.safe_load(File.read(File.join(FIXTURES, 'globnotes-deployment.yml'))).freeze
  INPUTS = AgentArtifacts::Loader.new(ROOT)

  def setup
    @loader = INPUTS.dup
    @registry = Marshal.load(Marshal.dump(INPUTS.registry))
    @loader.instance_variable_set(:@registry, @registry)
    @script = INPUTS.scripts.find { |s| s['slug'] == 'cops' }.dup
    # Unit and writer tests always exercise the golden authored case, even at
    # commits before the catalogue authors it. Keep INPUTS untouched for the
    # single optional live-entry check below. Other catalogue inputs stay real.
    frontmatter, notes = INPUTS.documents.fetch('globnotes')
    fixture = Marshal.load(Marshal.dump(GLOBNOTES_DOCUMENT))
    @loader.instance_variable_set(:@documents, INPUTS.documents.merge('globnotes' => [frontmatter.merge(fixture), notes]))
  end

  def builder
    AgentArtifacts::DescriptorBuilder.new(@loader)
  end

  def variables
    builder.build(@script).to_h { |v| [v['name'], v] }
  end

  def change_assignment(name)
    ast = Marshal.load(Marshal.dump(@loader.asts.fetch('cops')))
    assignment = ast['assigns'].find { |a| a['name'] == name }
    yield assignment, ast
    @loader.instance_variable_set(:@asts, @loader.asts.merge('cops' => ast))
  end

  def add_override(name, value)
    change_assignment('var_cpu') do |assignment, ast|
      added = assignment.merge('name' => name, 'default_value' => value)
      ast['assigns'] << added
    end
    @script['overrides'] = @script['overrides'] + [name]
  end

  def assert_failure(message)
    assert_match message, assert_raises(AgentArtifacts::Error) { yield }.message
  end

  def test_script_default_overrides_framework_default_but_not_domain
    cpu = variables.fetch('var_cpu')
    assert_equal 'script', cpu['origin']
    assert_equal({'kind' => 'literal', 'operator' => ':-', 'value' => '1'}, cpu['default'])
    assert_equal @registry['framework'].find { |v| v['name'] == 'var_cpu' }['domain'], cpu['domain']
    assert_includes cpu['evidence'], {'file' => 'scripts/lxc/cops.sh', 'line' => 13}
    assert cpu['evidence'].any? { |e| e['file'] == 'misc/build.func' }
    assert_equal 'uses_default', cpu['empty_semantics']
  end

  def test_inherited_framework_default_and_sensitive_flag
    vars = variables
    assert_equal 'framework', vars.fetch('var_ctid')['origin']
    assert_equal 'host_derived', vars.fetch('var_ctid')['default']['kind']
    assert vars.fetch('var_pw')['sensitive']
    refute vars.fetch('var_ssh_authorized_key')['sensitive']
  end

  def test_metadata_only_names_are_excluded
    assert_empty variables.keys & %w[var_arm64 var_keyctl var_port]
  end

  def test_git_conventions
    vars = variables
    assert_equal 'git_repo', vars.fetch('var_lxc_git_repo')['domain']['kind']
    assert_equal 'seblucas/cops', vars.fetch('var_lxc_git_repo')['default']['value']
    assert_equal 'git_ref', vars.fetch('var_lxc_git_tag')['domain']['kind']
    assert_equal '', vars.fetch('var_lxc_git_tag')['default']['value']
    assert_equal 'git_precedence', vars.fetch('var_lxc_pinned_commit')['rules'][0]['kind']
  end

  def test_unannotated_lxc_variable_has_explicit_plain_string_fallback
    add_override('var_lxc_example', '$(never-run)')
    variable = variables.fetch('var_lxc_example')
    assert_equal({'kind' => 'string'}, variable['domain'])
    assert_nil variable['help']
    assert_equal '$(never-run)', variable['default']['value']
  end

  def test_unknown_non_lxc_override_fails
    add_override('var_typo', 'yes')
    assert_failure(/unclassified override var_typo/) { variables }
  end

  def test_unknown_framework_variable_fails
    @registry['framework'] << @registry['framework'][0].merge('name' => 'var_typo')
    assert_failure(/unknown variable var_typo/) { builder }
  end

  def test_unknown_convention_fails
    @registry['conventions'] << @registry['conventions'][0].merge('name' => 'var_lxc_typo')
    assert_failure(/unknown variable var_lxc_typo/) { builder }
  end

  def test_unknown_metadata_name_fails
    @registry['metadata_only'] << @registry['metadata_only'][0].merge('name' => 'var_typo')
    assert_failure(/unknown variable var_typo/) { builder }
  end

  def test_unknown_script_fails
    @registry['scripts']['no-such-script'] = []
    assert_failure(/unknown script no-such-script/) { builder }
  end

  def test_unknown_script_annotation_variable_fails
    @registry['scripts']['cops'] = [@registry['scripts']['kasm'][0].merge('name' => 'var_typo')]
    assert_failure(/unknown variable var_typo/) { builder }
  end

  def test_missing_domain_fails
    @registry['framework'][0].delete('domain')
    assert_failure(/descriptor without a domain/) { builder }
  end

  def test_registry_rules_have_no_unknown_fields
    rules = @registry['conventions'].flat_map { |entry| entry.fetch('rules', []) }
    rules.each { |rule| assert_empty rule.keys - %w[kind message variables] }
  end

  def test_malformed_rule_fails_at_registry_boundary
    @registry['conventions'][0]['rules'] = [{'kind' => 'git_precedence', 'message' => 'test', 'unexpected' => nil}]
    assert_failure(/invalid rule fields/) { builder }
  end

  def test_unknown_domain_field_fails
    @registry['framework'][0]['domain']['mn'] = 1
    assert_failure(/unknown domain fields mn/) { builder }
  end

  def test_out_of_domain_literal_script_default_fails
    change_assignment('var_cpu') { |a, _| a['default_value'] = '0' }
    assert_failure(/cops\/var_cpu: literal default "0" outside domain/) { variables }
  end

  def test_zero_padded_integer_literal_script_default_fails
    change_assignment('var_cpu') { |a, _| a['default_value'] = '08' }
    assert_failure(/cops\/var_cpu: literal default "08" outside domain/) { variables }
  end

  def test_bad_framework_default_fails
    @registry['framework'][0]['default']['value'] = '0'
    assert_failure(/framework\/var_cpu: literal default "0" outside domain/) { builder }
  end

  def test_script_annotation_cannot_replace_framework_constraints
    @registry['scripts']['cops'] = [@registry['framework'][0].merge('domain' => {'kind' => 'string'})]
    assert_failure(/cannot replace framework domain/) { variables }
  end

  def test_unset_only_operator_allows_empty
    change_assignment('var_cpu') { |a, _| a['default_operator'] = '-' }
    assert_equal 'empty_allowed', variables.fetch('var_cpu')['empty_semantics']
  end

  def test_expression_default_is_not_evaluated
    expression = "var_cpu=\"\${var_cpu:-$(\n  printf '\u00e9\u{1f33f}'\n)}\""
    prefix = "  other='\u00e9\u{1f33f}'; "
    change_assignment('var_cpu') do |assignment, ast|
      assignment['default_is_literal'] = false
      lines = expression.split("\n")
      assignment.merge!('start_col' => prefix.bytesize + 1, 'end_col' => lines.last.bytesize + 1,
                        'end_line' => assignment['line'] + lines.size - 1)
      ast['source_lines'][assignment['line'] - 1, lines.size] = (prefix + expression + '; echo next').split("\n")
    end
    default = variables.fetch('var_cpu')['default']
    assert_equal 'expression', default['kind']
    assert_equal expression, default['value']
  end

  def test_catalogue_ast_disagreement_fails
    @script['overrides'] = @script['overrides'] - ['var_cpu']
    assert_failure(/overrides differ from AST/) { variables }
  end

  def test_duplicate_self_defaults_fail
    add_override('var_cpu', '2')
    @script['overrides'] = @script['overrides'].uniq
    assert_failure(/multiple self-default assignments/) { variables }
  end

  def test_bad_evidence_fails
    @registry['framework'][0]['evidence'] << {'file' => 'misc/build.func', 'match' => 'missing-source-anchor-fixture'}
    assert_failure(/misc\/build.func: missing anchor.*missing-source-anchor-fixture/) { builder }
  end

  def test_ambiguous_evidence_anchor_fails_without_disambiguation
    @registry['framework'][0]['evidence'] << {'file' => 'misc/build.func', 'match' => 'local '}
    assert_failure(/misc\/build.func: ambiguous anchor.*add exact context or occurrence/) { builder }
  end

  def test_resolved_anchor_must_actually_read_its_framework_variable
    @registry['framework'][0]['evidence'] = [{'file' => 'misc/build.func', 'match' => '-cores $CORE_COUNT'}]
    assert_failure(/unknown variable var_cpu \(no cited build.func read\)/) { builder }
    # An allowlist/case label contains var_cpu but does not read its value.
    @registry['framework'][0]['evidence'] = [{'file' => 'misc/build.func', 'match' => 'var_cpu)'}]
    assert_failure(/unknown variable var_cpu \(no cited build.func read\)/) { builder }
  end

  def with_source(path, source)
    loader = @loader.dup
    loader.instance_variable_set(:@text, @loader.instance_variable_get(:@text).merge(path => source))
    loader.instance_variable_set(:@lines, @loader.instance_variable_get(:@lines).merge(path => source.lines))
    loader
  end

  def test_anchor_resolution_survives_line_insertions_and_preserves_wire_shape
    anchor = @registry['framework'][0]['evidence'][0]
    before = AgentArtifacts::SourceEvidence.new(@loader).resolve(anchor)
    @loader = with_source('misc/build.func', "# unrelated inserted line\n\n" + @loader.read('misc/build.func'))
    after = builder.evidence(anchor)
    assert_equal before.merge('line' => before['line'] + 2), after
    vars = variables
    assert_includes vars['var_cpu']['evidence'], after
    assert vars.values.flat_map { |v| v['evidence'] }.all? { |e| e.keys.sort == %w[file line] }
    assert_equal %w[0 1], vars['var_onboot']['domain']['values']
    assert_includes vars['var_ssh']['help'], 'This does not disable SSH or close port 22.'
    assert_includes vars['var_ssh_authorized_key']['help'], 'independently of var_ssh'
  end

  def test_anchor_context_occurrence_and_failure_contract
    path = 'misc/build.func'
    loader = with_source(path, "first block\n  repeated read\nsecond block\n  repeated read\n")
    resolver = AgentArtifacts::SourceEvidence.new(loader)
    anchor = {'file' => path, 'match' => 'repeated read'}
    assert_failure(/ambiguous anchor/) { resolver.resolve(anchor) }
    assert_equal({'file' => path, 'line' => 4}, resolver.resolve(anchor.merge('occurrence' => 2)))
    assert_equal({'file' => path, 'line' => 2}, resolver.resolve(anchor.merge('context' => "first block\n  repeated read")))
    assert_failure(/occurrence 3 missing/) { resolver.resolve(anchor.merge('occurrence' => 3)) }
    assert_failure(/missing context/) { resolver.resolve(anchor.merge('context' => 'absent context')) }
    assert_failure(/not found within context/) { resolver.resolve(anchor.merge('context' => 'second block')) }
    assert_failure(/occurrence must be a positive integer/) { resolver.resolve(anchor.merge('occurrence' => 0)) }
    assert_failure(/context must be a nonempty/) { resolver.resolve(anchor.merge('context' => '')) }
    assert_failure(/must be an anchor/) { resolver.resolve('misc/build.func:1') }
    assert_failure(/must be an anchor/) { resolver.resolve(anchor.merge('line' => 1)) }
    assert_failure(/source file does not exist inside repository/) { resolver.resolve(anchor.merge('file' => 'absent-file')) }
    assert_failure(/source file does not exist inside repository/) { resolver.resolve(anchor.merge('file' => '../misc/build.func')) }
  end

  def test_repeated_registry_anchors_keep_the_reviewed_source_ownership
    %w[var_os var_version].each do |name|
      anchor = @registry['framework'].find { |r| r['name'] == name }['evidence'].find { |r| r['match'].start_with?('TEMPLATE_SEARCH=') }
      ref = builder.evidence(anchor)
      assert_includes @loader.lines(ref['file'])[ref['line']], 'case "$PCT_OSTYPE" in'
    end
    hook = @loader.asts['kosmozoo']['functions'].find { |f| f['name'] == 'install_script' }
    %w[var_lxc_kosmozoo_state var_lxc_kosmozoo_cache].each do |name|
      anchor = @registry['scripts']['kosmozoo'].find { |r| r['name'] == name }['evidence'].find { |r| r['match'].start_with?('[[ "$path/"') }
      ref = builder.evidence(anchor)
      assert ref['line'].between?(hook['start_line'], hook['end_line'])
    end
  end

  def test_ambiguous_registry_sections_fail
    @registry['metadata_only'] << {'name' => 'var_cpu', 'reason' => 'test conflict', 'evidence' => [@registry['framework'][0]['evidence'][0]]}
    assert_failure(/metadata_only conflicts/) { builder }
  end

  def test_domain_boundaries_and_git_refs
    domains = @registry['framework'].to_h { |r| [r['name'], r['domain']] }
    {'var_cpu' => [%w[1 128], %w[0 129 1.0]], 'var_vlan' => [%w[1 4094], %w[0 4095]],
     'var_mtu' => [%w[576 65535], %w[575 65536]], 'var_tun' => [%w[yes no], %w[1 true]]}.each do |name, (valid, invalid)|
      valid.each { |v| assert AgentArtifacts::Domain.valid?(v, domains.fetch(name)), "#{name}=#{v}" }
      invalid.each { |v| refute AgentArtifacts::Domain.valid?(v, domains.fetch(name)), "#{name}=#{v}" }
    end
    domain = {'kind' => 'git_ref'}
    %w[main v1.2.3 feature/topic].each { |v| assert AgentArtifacts::Domain.valid?(v, domain) }
    ['-main', '../main', 'a..b', '.main', 'a.lock', 'a.lock/b', 'a@{b', 'a b', "main\n", 'a\\b', 'a*'].each { |v| refute AgentArtifacts::Domain.valid?(v, domain), v.inspect }
  end

  def test_network_and_path_formats
    networks = {'kind' => 'string', 'format' => 'ipv4_network'}
    %w[dhcp 10.0.0.1/24 10.0.0.1/24-10.0.0.20/24].each { |v| assert AgentArtifacts::Domain.valid?(v, networks) }
    %w[10.0.0.1/0 256.0.0.1/24 10.0.0.1/33 10.0.0.1 10.0.0.1/24-].each { |v| refute AgentArtifacts::Domain.valid?(v, networks) }
    paths = {'kind' => 'string', 'format' => 'absolute_path'}
    assert AgentArtifacts::Domain.valid?('/var/lib/app/tmp', paths)
    ['/', 'relative', '/a//b', '/a/../b', '/a/./b', "/a\nb"].each { |v| refute AgentArtifacts::Domain.valid?(v, paths) }
  end

  def registry_domain(name, slug = nil)
    rows = slug ? @registry.fetch('scripts').fetch(slug) : @registry.fetch('framework')
    rows.find { |row| row['name'] == name }.fetch('domain')
  end

  def assert_domain_cases(domain, good, bad)
    good.each { |v| assert AgentArtifacts::Domain.valid?(v, domain), v.inspect }
    bad.each { |v| refute AgentArtifacts::Domain.valid?(v, domain), v.inspect }
  end

  def test_storage_id_domains
    descriptors = variables
    %w[var_container_storage var_template_storage].each do |name|
      assert_domain_cases(descriptors.fetch(name).fetch('domain'), %w[ssd-1 a local.ssd], ['1abc', 'abc.', 'a b'])
    end
  end

  def test_network_range_has_one_prefix_and_ascending_addresses
    assert_domain_cases(registry_domain('var_net'), %w[dhcp 10.0.0.1/24 10.0.0.9/24-10.0.0.10/24 10.0.0.1/24-10.0.0.1/24],
                        %w[10.0.0.1/24-10.0.0.9/25 10.0.0.10/24-10.0.0.9/24 10.0.0.08/24-10.0.0.10/24])
  end

  def test_receivers_require_canonical_paths_but_globnotes_normalizes
    {'readarr' => %w[var_lxc_tmpdir], 'kosmozoo' => %w[var_lxc_kosmozoo_state var_lxc_kosmozoo_cache]}.each do |slug, names|
      names.each { |name| assert_domain_cases(registry_domain(name, slug), ['/data/app'], %w[/data/app/ /data//app /]) }
    end
    %w[var_lxc_globnotes_index_path var_lxc_globnotes_metadata_path].each do |name|
      assert_domain_cases(registry_domain(name, 'globnotes'), ['/data/app/', ''], [])
    end
  end

  def test_strata_port_is_a_json_integer_literal
    assert_domain_cases(registry_domain('var_lxc_port', 'strata'), %w[1 80 65535], %w[080 0 65536 +80])
  end

  def test_seed_list_matches_installer_syntax_not_folder_access
    assert_domain_cases(registry_domain('var_lxc_kosmozoo_hosts', 'kosmozoo'),
                        ['', ' ', 'one=localhost', ' One = host:00080 , one = folder:/disk/not-mounted here ', 'a=host:65535'],
                        ['one', 'a=host,a=other', 'a=', 'a=b,', 'a=b,,c=d', 'a=b, ,c=d', 'a=http://host',
                         'a=folder:relative', 'a=b:0', 'a=b:65536', 'a=b:99999999999999999', "a=folder:/b\nc"])
  end

  def test_tag_registry_fixture_and_source_boundary
    tags = %w[ebook dns 3d-printing finance expense-sharing]
    registry = CatalogueTags.new('canonical' => tags, 'aliases' => {'eBook' => 'ebook', 'finance;expense-sharing' => %w[finance expense-sharing]})
    path = '_lxc/fixture.md'
    assert_match(/expected canonical tags \["ebook"\]/, assert_raises(ArgumentError) { registry.validate_source(['eBook'], path) }.message)
    assert_match(/unregistered catalogue tags \["bad_tag"\]/, assert_raises(ArgumentError) { registry.validate_source(['bad_tag'], path) }.message)
    assert_equal %w[ebook dns 3d-printing], registry.validate_source(%w[ebook dns 3d-printing], path)
    assert_raises(ArgumentError) { CatalogueTags.new('canonical' => tags, 'aliases' => {'old' => 'BAD'}) }
    assert_raises(ArgumentError) { CatalogueTags.new('canonical' => tags, 'aliases' => {'old' => 'other', 'other' => 'ebook'}) }
  end

  def test_resources_are_owned_by_script_ast
    frontmatter = @loader.documents.fetch('cops')[0].dup
    builder.validate_resources!(@script, frontmatter)
    frontmatter['cpu'] = 99
    assert_failure(/_lxc\/cops.md: cpu=99 .*differs from script default 1/) { builder.validate_resources!(@script, frontmatter) }
    frontmatter['cpu'] = 1
    @script['cpu'] = 99
    assert_failure(/scripts.json 99.*differs from script default 1/) { builder.validate_resources!(@script, frontmatter) }
  end

  def test_ast_compatibility_facts_are_not_a_support_list
    jellyfin = @loader.scripts.find { |s| s['slug'] == 'jellyfin' }
    facts = builder.compatibility(jellyfin)
    assert_equal({'os' => 'ubuntu', 'version' => '24.04'}, facts['declared_target'])
    assert_includes facts['package_managers'].map { |p| p['manager'] }, 'apt'
    assert facts['package_managers'].all? { |p| p['hook'] == 'install_script' && p['evidence'][0]['file'] == 'scripts/lxc/jellyfin.sh' }
    refute facts.key?('supported_os')
    %w[strata frigate kosmozoo].each do |slug|
      entry = @loader.scripts.find { |s| s['slug'] == slug }
      assert_equal 1, builder.compatibility(entry)['requirements'].size
    end
    # Comments/heredocs and update-only package commands cannot become facts.
    ast = Marshal.load(Marshal.dump(@loader.asts.fetch('cops')))
    hook = ast['functions'].find { |f| f['name'] == 'install_script' }
    ast['source_lines'][hook['start_line']] = '# apk install is only prose'
    ast['tokens'] = [{'kind' => 'string-dq', 'start_line' => hook['start_line'] + 1, 'end_line' => hook['start_line'] + 1, 'start_col' => 3, 'end_col' => 6},
                     {'kind' => 'command', 'start_line' => hook['end_line'] + 10, 'end_line' => hook['end_line'] + 10, 'start_col' => 1, 'end_col' => 4}]
    @loader.instance_variable_set(:@asts, @loader.asts.merge('cops' => ast))
    assert_empty builder.compatibility(@script)['package_managers']
  end

  def test_exact_integer_limits_and_domain_facets
    domains = @registry['framework'].to_h { |r| [r['name'], r['domain']] }
    {'var_ram' => ['9223372036854775807', '9223372036854775808'], 'var_disk' => ['8796093022207', '8796093022208']}.each do |name, (valid, invalid)|
      assert AgentArtifacts::Domain.valid?(valid, domains[name])
      refute AgentArtifacts::Domain.valid?(invalid, domains[name])
      refute AgentArtifacts::Domain.valid?('9' * 33, domains[name])
    end
    assert_failure(/exact JSON integer or decimal string/) { AgentArtifacts::Domain.check!({'kind' => 'integer', 'max' => 9_223_372_036_854_775_807}, 'fixture') }
    AgentArtifacts::Domain.check!({'kind' => 'integer', 'max' => '9223372036854775807'}, 'fixture')
  end

  def test_all_direct_package_manager_spellings_come_from_command_spans
    ast = Marshal.load(Marshal.dump(@loader.asts.fetch('cops')))
    line = ast['functions'].find { |f| f['name'] == 'install_script' }['start_line'] + 1
    commands = %w[apt apt-get apk dnf yum zypper pacman emerge]
    ast['source_lines'][line - 1] = commands.join(' ')
    column = 1
    ast['tokens'] = commands.map do |command|
      token = {'kind' => 'command', 'start_line' => line, 'end_line' => line, 'start_col' => column, 'end_col' => column + command.size}
      column += command.size + 1
      token
    end
    @loader.instance_variable_set(:@asts, @loader.asts.merge('cops' => ast))
    facts = builder.compatibility(@script)
    assert_equal commands, facts['package_managers'].map { |p| p['command'] }
    assert_equal %w[apt apt apk dnf dnf zypper pacman emerge], facts['package_managers'].map { |p| p['manager'] }
  end

  def test_catalogue_is_the_only_description_owner
    scripts = @loader.scripts.map { |s| s['slug'] == 'cops' ? s.merge('description' => 'Catalogue-owned purpose, not the Markdown paragraph.') : s }
    @loader.instance_variable_set(:@scripts, scripts)
    Dir.mktmpdir('agent-description-', ENV.fetch('TMPDIR')) do |out|
      manifest = AgentArtifacts::Writer.new(@loader, out, 'https://public.example').run
      detail = JSON.parse(File.read("#{out}/agent/v1/#{manifest['revision']}/scripts/lxc/cops.json"))
      assert_equal 'Catalogue-owned purpose, not the Markdown paragraph.', detail['description']
      assert_includes detail['notes_markdown'], @loader.documents['cops'][1]
    end
  end

  def test_writer_rejects_injected_alias_and_resource_drift_before_publication
    %w[tag cpu].each do |case_name|
      loader = INPUTS.dup
      documents = Marshal.load(Marshal.dump(INPUTS.documents))
      if case_name == 'tag'
        documents['cops'][0]['tags'] = ['eBook']
        error = ArgumentError
        message = /_lxc\/cops.md: expected canonical tags \["ebook"\]/
      else
        documents['cops'][0]['cpu'] = 99
        error = AgentArtifacts::Error
        message = /_lxc\/cops.md: cpu=99 .*differs from script default 1/
      end
      loader.instance_variable_set(:@documents, documents)
      Dir.mktmpdir('agent-invalid-', ENV.fetch('TMPDIR')) do |out|
        assert_match(message, assert_raises(error) { AgentArtifacts::Writer.new(loader, out, 'https://public.example').run }.message)
        assert_empty Dir.children(out), 'failed generator must not publish partial artifacts'
      end
    end
  end

  def test_writer_exact_inventory_hashes_source_bytes_and_determinism
    set_authored_deployment('jellyfin', multi_authored.merge('verification' => [
      {'id' => 'service', 'kind' => 'service_status', 'context' => 'guest', 'intent' => 'read_only',
       'manager' => 'systemd', 'unit' => 'jellyfin.service', 'expected' => {'active' => 'active'}, 'evidence' => ['shared-path']}
    ]))
    Dir.mktmpdir('agent-artifacts-', ENV.fetch('TMPDIR')) do |out|
      writer = AgentArtifacts::Writer.new(@loader, out, 'https://example.test')
      first = writer.run
      before = Dir.glob("#{out}/agent/v1/**/*").select { |p| File.file?(p) }.to_h { |p| [p, File.binread(p)] }
      second = writer.run
      assert_equal first.reject { |k, _| k == 'generated_at' }, second.reject { |k, _| k == 'generated_at' }
      before.each { |path, bytes| assert_equal bytes, File.binread(path), path unless path.end_with?('/manifest.json') }
      # Three core artifacts (index/tags/framework), one effects artifact per
      # script, plus the independently authored verification and persistence sections.
      authored_sections = assert_optional_deployment_inventory(first)
      assert_equal first['counts']['lxc'] * 3 + 3 + AgentArtifacts::Schemas.all.size + authored_sections, first['artifacts'].size
      schema_aliases = Dir.glob("#{out}/agent/v1/schema/*.json")
      assert_equal AgentArtifacts::Schemas.all.size, schema_aliases.size
      assert_equal first['artifacts'].size + 1 + schema_aliases.size, before.size
      first['artifacts'].each { |a| assert_equal a['sha256'], Digest::SHA256.file(File.join(out, a['path'])).hexdigest }
      first['counts']['lxc'].times do |i|
        slug = @loader.scripts[i]['slug']
        assert_equal @loader.sources.fetch(slug), File.binread("#{out}/agent/v1/#{first['revision']}/source/lxc/#{slug}.sh")
      end
      index = JSON.parse(File.read("#{out}/agent/v1/#{first['revision']}/index.json"))
      assert index['scripts'].all? { |s| s['url'].start_with?('https://example.test/') }
      patterns = []
      sections_by_slug = {}
      index['scripts'].each do |s|
        assert_equal @loader.scripts.find { |original| original['slug'] == s['slug'] }['description'], s['description']
        refute s.key?('search'), 'tokens are prepared only by the ESM search owner'
        detail = JSON.parse(File.read("#{out}/agent/v1/#{first['revision']}/scripts/lxc/#{s['slug']}.json"))
        sections_by_slug[s['slug']] = detail.fetch('deployment').fetch('sections').keys
        detail['variables'].each do |variable|
          pattern = variable.fetch('domain')['pattern']
          patterns << [s['slug'], variable['name'], pattern] unless pattern.nil?
        end
        %w[cpu ram disk].each do |resource|
          variable = detail['variables'].find { |v| v['name'] == "var_#{resource}" }
          assert_equal s[resource].to_s, variable['default']['value'], "#{s['slug']}/#{resource}"
        end
      end
      expected = AgentArtifacts::Publication.expected_paths(AgentArtifacts::Publication::CONTRACT,
                                                            index['scripts'].map { |s| s['slug'] }, sections_by_slug)
      assert_equal expected, first['artifacts'].to_set { |a| a.fetch('path').delete_prefix("agent/v1/#{first['revision']}/") }
      assert_mcp_patterns_compile(patterns)
      assert_equal CatalogueTags.load(ROOT).aliases, index['tag_aliases']
    end
  end

  def test_publication_fixture_parity
    contract_dir = File.join(__dir__, 'contract')
    contract = JSON.parse(File.read(File.join(contract_dir, 'publication.json')))
    fixture = JSON.parse(File.read(File.join(contract_dir, 'publication-fixture.json')))
    assert_equal fixture.fetch('expected').to_set,
                 AgentArtifacts::Publication.expected_paths(contract, fixture.fetch('slugs'), fixture.fetch('sections_by_slug'))
  end

  def test_writer_rejects_missing_and_extra_payload_paths_before_publication
    deployments = AgentArtifacts::DeploymentBuilder.new(@loader)
    build = deployments.method(:build)
    summary, sections = build.call(@script, builder.build(@script))
    effects = 'deployment/lxc/cops/effects.json'
    extra = 'deployment/lxc/fixture/effects.json'
    cases = {"missing" => [effects, sections.reject { |path, _| path == effects }],
             "extra" => [extra, sections.merge(extra => sections.fetch(effects))]}
    cases.each do |kind, (path, payload)|
      changed_build = ->(script, variables) { script['slug'] == @script['slug'] ? [summary, payload] : build.call(script, variables) }
      deployments.stub(:build, changed_build) do
        AgentArtifacts::DeploymentBuilder.stub(:new, deployments) do
          Dir.mktmpdir('agent-inventory-', ENV.fetch('TMPDIR')) do |out|
            error = assert_raises(AgentArtifacts::Error) { AgentArtifacts::Writer.new(@loader, out, 'https://example.test').run }
            assert_includes error.message, "#{kind} [#{path.inspect}]"
            assert_empty Dir.children(out)
          end
        end
      end
    end
  end

  def assert_mcp_patterns_compile(patterns)
    refute_empty patterns
    # Both the MCP schema and value validator compile with no RegExp flags.
    check = <<~JS
      const fs = require('node:fs');
      for (const [slug, name, pattern] of JSON.parse(fs.readFileSync(0, 'utf8'))) {
        try { new RegExp(pattern); }
        catch (error) { throw new Error(`${slug}/${name}: ${JSON.stringify(pattern)}`, { cause: error }); }
      }
    JS
    stdout, stderr, status = Open3.capture3('node', '-e', check, stdin_data: JSON.generate(patterns))
    assert status.success?, stdout + stderr
  end

  def test_domain_rejects_nonportable_patterns
    row = @registry['framework'].find { |entry| entry['name'] == 'var_ctid' }
    ['^[0-9]++$', '^[0-9]{3,5}+$', '^(?>[0-9]+)$', '\\A[0-9]+\\z', '^[[:digit:]]+$',
     '^[0-9&&[^0]]+$', '^(?i:[a-z]+)$', nil].each do |pattern|
      row.fetch('domain')['pattern'] = pattern
      assert_failure(%r{framework/var_ctid: invalid domain pattern}) { builder }
    end
    ['^[0-9]+$', '^(?:[0-9]+?)$', '^(?<!a)[0-9]+$'].each do |pattern|
      row.fetch('domain')['pattern'] = pattern
      assert_equal pattern, variables.fetch('var_ctid').fetch('domain').fetch('pattern')
    end
    assert_mcp_patterns_compile([['fixture', 'var_ctid', '^(?<!a)[0-9]+$']])
  end

  def test_writer_rejects_unloadable_site_urls
    invalid = ['https://example.test:65536', 'https://example.test:0', 'file://example.test',
               'https:///path', 'https://:4000', 'https://[::g]/path', 'https://999.1.1.1',
               'https://example.test:/path', 'https://user@example.test', 'https://example.test/path?',
               'https://example.test/path#', 'https://example.test/path\\part']
    Dir.mktmpdir('agent-site-url-', ENV.fetch('TMPDIR')) do |out|
      invalid.each do |url|
        error = assert_raises(AgentArtifacts::Error, url) { AgentArtifacts::Writer.new(@loader, out, url) }
        assert_match(/site URL/, error.message)
      end
      assert_empty Dir.children(out)
      manifest = AgentArtifacts::Writer.new(@loader, out, 'http://localhost:4000/site_(dev)/').run
      assert_equal 'http://localhost:4000/site_(dev)', manifest.fetch('site_url')
    end
  end

  def test_writer_rejects_malformed_descriptors_before_publication
    invalid_fields = {'help' => false, 'sensitive' => 'false', 'domain/suggestions' => [1],
                      'default' => {'kind' => 'expression'}}
    row = @registry['framework'].find { |entry| entry['name'] == 'var_ctid' }
    invalid_fields.each do |field, value|
      parent, key = field.include?('/') ? [row.fetch(field.split('/').first), field.split('/').last] : [row, field]
      before = parent.dup
      parent[key] = value
      Dir.mktmpdir('agent-invalid-descriptor-', ENV.fetch('TMPDIR')) do |out|
        assert_failure(%r{scripts/lxc/[^/]+\.json/variables/\d+/(?:#{field})(?:/0)?:}) do
          AgentArtifacts::Writer.new(@loader, out, 'https://public.example').run
        end
        assert_empty Dir.children(out)
      end
      parent.replace(before)
    end
  end

  def test_revision_includes_only_published_mirror_urls
    config = YAML.safe_load(File.read(File.join(FIXTURES, 'mirrors.yml')))
    Dir.mktmpdir('agent-mirror-revision-', ENV.fetch('TMPDIR')) do |out|
      publish = lambda do |mirrors|
        @loader.instance_variable_set(:@mirrors, AgentArtifacts.enabled_mirrors(mirrors, UPSTREAM))
        AgentArtifacts::Writer.new(@loader, out, 'https://public.example').run.fetch('revision')
      end
      first = publish.call(config)
      config['codeberg']['url'] = 'https://new-mirror.example/main'
      assert_equal first, publish.call(config)
      config['codeberg']['enabled'] = true
      enabled = publish.call(config)
      refute_equal first, enabled
      assert_equal enabled, publish.call(config.to_a.reverse.to_h)
      config['codeberg']['url'] += '///'
      assert_equal enabled, publish.call(config)
      config['github']['url'] = 'https://new-primary.example/main'
      refute_equal enabled, publish.call(config)
    end
  end

  def assert_optional_deployment_inventory(manifest)
    %w[verification persistence].sum do |section|
      expected = @loader.documents.filter_map do |slug, (frontmatter, _)|
        deployment = frontmatter.fetch('deployment', {})
        next if deployment.fetch(section, []).empty? && !(section == 'verification' && deployment.key?('first_run'))

        "agent/v1/#{manifest.fetch('revision')}/deployment/lxc/#{slug}/#{section}.json"
      end
      actual = manifest.fetch('artifacts').map { |artifact| artifact.fetch('path') }.grep(%r{/deployment/lxc/[^/]+/#{section}\.json\z})
      assert_equal expected.sort, actual.sort, "#{section} artifact inventory"
      expected.size
    end
  end

  def deployment_builder
    AgentArtifacts::DeploymentBuilder.new(@loader)
  end

  def set_authored_deployment(slug, value)
    frontmatter, notes = @loader.documents.fetch(slug)
    @loader.instance_variable_set(:@documents, @loader.documents.merge(slug => [frontmatter.merge('deployment' => value), notes]))
  end

  def assert_writer_rejects_malformed_deployment(value)
    set_authored_deployment('cops', value)
    Dir.mktmpdir('agent-invalid-deployment-', ENV.fetch('TMPDIR')) do |out|
      assert_failure(/deployment: wrong type/) { AgentArtifacts::Writer.new(@loader, out, 'https://public.example').run }
      assert_empty Dir.children(out), 'invalid deployment must not publish partial artifacts'
    end
  end

  def test_writer_rejects_false_deployment
    assert_writer_rejects_malformed_deployment(false)
  end

  def test_writer_rejects_null_deployment
    assert_writer_rejects_malformed_deployment(nil)
  end

  def globnotes
    @loader.scripts.find { |s| s['slug'] == 'globnotes' }
  end

  def authored
    Marshal.load(Marshal.dump(GLOBNOTES_DOCUMENT.fetch('deployment')))
  end

  def multi_authored
    YAML.safe_load(File.read(File.join(FIXTURES, 'multi-upstream-deployment.yml')))
  end

  def deployment_variables
    @loader.overrides('globnotes').map { |v| {'name' => v['name']} }
  end

  def validate_deployment(value)
    deployment_builder.validate_authored!(value, globnotes, deployment_variables)
  end

  def standalone_mirror_reader(source)
    first = source.index("\ndef load_mirrors(root)\n")
    raise ArgumentError, 'Standalone mirror fixture is missing def load_mirrors(root)' unless first
    boundary = "\ndef build_git_index\n"
    last = source.index(boundary, first)
    raise ArgumentError, "Standalone mirror fixture is missing #{boundary.strip}" unless last
    mirror_reader = Object.new
    mirror_reader.instance_eval(source[first...last])
    mirror_reader
  end

  def test_standalone_mirror_reader_rejects_missing_end_delimiter
    source = "\ndef load_mirrors(root)\nend\n"
    error = assert_raises(ArgumentError) { standalone_mirror_reader(source) }
    assert_equal 'Standalone mirror fixture is missing def build_git_index', error.message
  end

  def test_enabled_mirrors_filter_and_reenable_without_publishing_flag
    fixture_path = File.join(FIXTURES, 'mirrors.yml')
    mirrors = YAML.safe_load(File.read(fixture_path))
    assert_equal ['github'], AgentArtifacts.enabled_mirrors(mirrors, UPSTREAM).keys
    mirrors['codeberg']['enabled'] = true
    enabled = AgentArtifacts.enabled_mirrors(mirrors, UPSTREAM)
    assert_equal %w[github codeberg], enabled.keys
    assert_equal ['url'], enabled['codeberg'].keys
    assert_includes enabled['codeberg']['url'], 'scripts-underground/proxmox'
    # Exercise the standalone generator's actual mirror owner without running
    # its catalogue-writing CLI a second time inside this fixture.
    mirror_reader = standalone_mirror_reader(@loader.read('tools/regen-scripts-json.rb'))
    Dir.mktmpdir('agent-mirrors-', ENV.fetch('TMPDIR')) do |root|
      FileUtils.mkdir_p(File.join(root, '_data'))
      config = File.join(root, '_data/mirrors.yml')
      FileUtils.cp(fixture_path, config)
      assert_equal ['github'], mirror_reader.send(:load_mirrors, root).keys
      File.write(config, YAML.dump(mirrors))
      assert_equal %w[github codeberg], mirror_reader.send(:load_mirrors, root).keys
    end
  end

  def test_enabled_mirrors_require_consumer_compatible_https_bases
    bad_urls = [nil, 'http://example.test/main', 'https:///main', 'https://example.test:65536/main',
                'https://example.test/mirror(a)/main', 'https://example.test/main?', 'https://example.test/main#',
                'https://user@example.test/main', 'https://example.test/./main', 'https://example.test/%2e%2e/main']
    bad_urls.each do |url|
      mirrors = {'bad' => {'url' => url, 'enabled' => false}}
      assert_empty AgentArtifacts.enabled_mirrors(mirrors, UPSTREAM)
      mirrors['bad']['enabled'] = true
      error = assert_raises(AgentArtifacts::Error, url.inspect) { AgentArtifacts.enabled_mirrors(mirrors, UPSTREAM) }
      assert_match(/mirror.*bad/, error.message)
    end
    url = 'HTTPS://EXAMPLE.TEST:443/{owner}/{repo}/main///'
    assert_equal({'github' => {'url' => 'https://example.test/scripts-underground/proxmox/main'}},
                 AgentArtifacts.enabled_mirrors({'github' => {'url' => url}}, UPSTREAM))
    assert_equal 'https://example.test/someone/fork/main',
                 AgentArtifacts.enabled_mirrors({'github' => {'url' => url}}, %w[someone fork]).dig('github', 'url')
  end

  def test_fixture_authored_globnotes_schema_crosschecks_and_missing_metadata
    refs = validate_deployment(authored)
    assert refs.values.flatten.all? { |r| r['review_status'] != 'needs_review' }
    assert_includes refs['gn3-endpoint'][0]['url'], '/blob/214f6e145787973cebfcd9d7888b5f54329fd256/'
    summary, sections = deployment_builder.build(globnotes, deployment_variables)
    assert_equal 'current', summary['authored']['status']
    assert_equal 'deno', summary['authored']['runtimes'][0]['name']
    assert_equal %w[effects persistence verification], summary['sections'].keys.sort
    assert_equal 3, sections.values.find { |s| s['section'] == 'verification' }['items'].size
    assert_operator JSON.generate(summary).bytesize, :<=, 2048
    summary, sections = deployment_builder.build(@script, [])
    assert_equal 'not_authored', summary['authored']['status']
    assert_equal ['effects'], summary['sections'].keys
    refute sections.values[0].key?('verification')
  end

  def test_authored_http_predicate_accepts_whole_document_pointer
    value = authored
    probe = value.fetch('verification').find { |item| item['id'] == 'release-identity' }
    predicate = {'op' => 'type', 'pointer' => '', 'value' => 'boolean'}
    probe['json'] = [predicate]
    validate_deployment(value)

    set_authored_deployment('globnotes', value)
    _, sections = deployment_builder.build(globnotes, deployment_variables)
    document = sections.fetch('deployment/lxc/globnotes/verification.json')
    published = document.fetch('items').find { |item| item['id'] == probe['id'] }
    assert_equal [predicate], published.fetch('json')
    assert AgentArtifacts::DeploymentSchema.validate!(document, AgentArtifacts::DeploymentSchema.published.fetch('deployment-section'))

    assert_failure(%r{deployment/notes_ref: empty string}) { validate_deployment(value.merge('notes_ref' => '')) }
    predicate['pointer'] = '/bad~2'
    assert_failure(%r{deployment/verification/\d+: invalid variant}) { validate_deployment(value) }
  end

  def test_first_run_without_probes_publishes_verification
    value = @loader.documents.fetch('globnotes')[0].fetch('deployment')
    value['verification'] = []
    summary, sections = deployment_builder.build(globnotes, deployment_variables)
    path = 'deployment/lxc/globnotes/verification.json'
    assert_equal({'artifact_path' => path, 'total' => 0}, summary['sections']['verification'])
    document = sections.fetch(path)
    assert_empty document['items']
    assert_equal value['first_run'], document['first_run']
    document['first_run'].fetch('evidence').each { |id| refute_empty document['evidence'].fetch(id) }
    assert AgentArtifacts::DeploymentSchema.validate!(document, AgentArtifacts::DeploymentSchema.published['deployment-section'])
    assert deployment_builder.publish_section?('verification', [], value)
    refute deployment_builder.publish_section?('persistence', [], value)

    value.delete('first_run')
    summary, sections = deployment_builder.build(globnotes, deployment_variables)
    refute summary['sections'].key?('verification')
    refute sections.key?(path)
    refute deployment_builder.publish_section?('verification', [], value)
  end

  def test_live_globnotes_deployment_when_authored
    value = INPUTS.documents.fetch('globnotes')[0]['deployment']
    skip '_lxc/globnotes.md has no deployment object at this commit; validator coverage uses fixtures' unless value
    refs = AgentArtifacts::DeploymentBuilder.new(INPUTS).validate_authored!(value, globnotes, deployment_variables)
    assert_equal value.fetch('evidence').keys.sort, refs.keys.sort
    assert refs.values.flatten.none? { |ref| ref['review_status'] == 'needs_review' }
    assert_equal '_lxc/globnotes.md', refs.fetch('gn-notes').first.fetch('file')
    assert_equal '3.1.1', value.dig('reviewed_against', 'application', 'version')
    assert_equal 80, value['listeners'].find { |listener| listener['primary'] }['port_default']
    roots = value['persistence'].to_h { |root| [root['id'], root.dig('path', 'default')] }
    assert_equal '/var/lib/globnotes/notes', roots.fetch('notes')
    assert_equal '/var/lib/globnotes/state', roots.fetch('app-state')
    assert value['first_run']['setup_required']
    assert_includes value['effects'].find { |effect| effect['id'] == 'offline-recovery-helper' }['summary'], 'globnotes-offline'
    assert value['unknowns'].any? { |note| note.include?('v2 installations stay on 2.x') }
  end

  def test_named_upstreams_resolve_each_reference_to_its_own_commit
    value = multi_authored
    refs = validate_deployment(value).fetch('shared-path')
    assert_equal %w[core packaging docs], refs.map { |ref| ref['repository'] }
    value['reviewed_against']['upstreams'].zip(refs).each do |identity, ref|
      assert_equal identity['repo'], ref['repo']
      assert_equal identity['commit'], ref['commit']
      assert_equal "#{identity['repo']}/blob/#{identity['commit']}/README.md#L1-L10", ref['url']
      assert_equal 'pinned_source_review_only', ref['review_status']
    end
    # The display tag is never used as the immutable citation selector.
    value['reviewed_against']['upstreams'][0]['tag'] = 'another-display-label'
    assert_equal refs, validate_deployment(value).fetch('shared-path')
  end

  def test_upstream_citations_encode_file_path_segments
    value = multi_authored
    file = "docs/a#b +100%/caf\u00e9.md"
    value['evidence']['shared-path'][0]['file'] = file
    ref = validate_deployment(value).fetch('shared-path').first
    assert_equal file, ref['file']
    url = "#{ref['repo']}/blob/#{ref['commit']}/docs/a%23b%20%2B100%25/caf%C3%A9.md#L1-L10"
    assert_equal url, ref['url']
    assert_equal url, deployment_builder.upstream_citation_url(value['reviewed_against']['upstreams'].first, ref)
  end

  def test_legacy_application_and_named_upstreams_share_one_namespace
    value = authored
    legacy = validate_deployment(value)
    value['reviewed_against']['upstreams'] = multi_authored['reviewed_against']['upstreams']
    value['evidence']['multiple'] = multi_authored['evidence']['shared-path']
    refs = validate_deployment(value)
    legacy.each { |id, references| assert_equal references, refs[id], id }
    assert_equal %w[core packaging docs], refs['multiple'].map { |ref| ref['repository'] }
    value['reviewed_against']['upstreams'] << value['reviewed_against']['application'].merge('name' => 'application')
    assert_failure(/duplicate upstream name/) { validate_deployment(value) }

    # The list can express application without the legacy field as well.
    value = authored
    identity = value['reviewed_against'].delete('application')
    value['reviewed_against']['upstreams'] = [identity.merge('name' => 'application')]
    assert_equal legacy, validate_deployment(value)
  end

  def test_named_upstreams_reject_missing_pins_unknown_names_and_malformed_entries
    cases = {
      'unknown reference' => [->(v) { v['evidence']['shared-path'][0]['repository'] = 'absent' }, /unknown upstream name/],
      'no application fallback' => [->(v) { v['evidence']['shared-path'][0]['repository'] = 'application' }, /unknown upstream name/],
      'duplicate name' => [->(v) { v['reviewed_against']['upstreams'] << v['reviewed_against']['upstreams'][0].dup }, /duplicate upstream name/],
      'missing commit despite tag' => [->(v) { v['reviewed_against']['upstreams'][0].delete('commit') }, /missing fields commit/],
      'short commit' => [->(v) { v['reviewed_against']['upstreams'][0]['commit'] = '83d0d0e' }, /invalid format/],
      'branch instead of commit' => [->(v) { v['reviewed_against']['upstreams'][0]['commit'] = 'main' }, /invalid format/],
      'unused missing commit' => [->(v) { v['reviewed_against']['upstreams'] << {'name' => 'unused', 'repo' => 'https://github.com/example/unused'} }, /missing fields commit/],
      'missing name' => [->(v) { v['reviewed_against']['upstreams'][0].delete('name') }, /missing fields name/],
      'missing repo' => [->(v) { v['reviewed_against']['upstreams'][0].delete('repo') }, /missing fields repo/],
      'invalid repo' => [->(v) { v['reviewed_against']['upstreams'][0]['repo'] = 'http://example.test/repo' }, /invalid format/],
      'credentials' => [->(v) { v['reviewed_against']['upstreams'][0]['repo'] = 'https://user:secret@example.test/repo' }, /invalid format/],
      'unknown field' => [->(v) { v['reviewed_against']['upstreams'][0]['typo'] = true }, /unknown fields typo/],
      'invalid tag type' => [->(v) { v['reviewed_against']['upstreams'][0]['tag'] = {} }, /wrong type/],
      'empty list' => [->(v) { v['reviewed_against']['upstreams'] = [] }, /empty array/],
      'not a list' => [->(v) { v['reviewed_against']['upstreams'] = {} }, /wrong type/]
    }
    cases.each do |label, (change, message)|
      value = multi_authored
      change.call(value)
      assert_match message, assert_raises(AgentArtifacts::Error, label) { validate_deployment(value) }.message, label
    end
  end

  def test_writer_publishes_named_upstream_schemas_and_commit_pinned_evidence
    value = multi_authored
    docs = Marshal.load(Marshal.dump(@loader.documents))
    docs['jellyfin'][0]['deployment'] = value
    @loader.instance_variable_set(:@documents, docs)
    Dir.mktmpdir('agent-upstreams-', ENV.fetch('TMPDIR')) do |out|
      manifest = AgentArtifacts::Writer.new(@loader, out, 'https://example.test').run
      root = File.join(out, 'agent/v1')
      schema = JSON.parse(File.read(File.join(root, 'schema/deployment-authored.json')))
      AgentArtifacts::DeploymentSchema.validate!(value, schema)
      invalid = Marshal.load(Marshal.dump(value))
      invalid['reviewed_against']['upstreams'][0].delete('commit')
      assert_failure(/missing fields commit/) { AgentArtifacts::DeploymentSchema.validate!(invalid, schema) }
      detail = JSON.parse(File.read(File.join(root, manifest['revision'], 'scripts/lxc/jellyfin.json')))
      assert_equal value['reviewed_against'], detail['deployment']['authored']['reviewed_against']
      section = JSON.parse(File.read(File.join(root, manifest['revision'], 'deployment/lxc/jellyfin/effects.json')))
      assert_equal value['reviewed_against'], section['reviewed_against']
      assert_equal validate_deployment(value)['shared-path'], section['evidence']['shared-path']
      %w[script deployment-section].zip([detail, section]).each do |name, document|
        contract = JSON.parse(File.read(File.join(root, "schema/#{name}.json")))
        assert AgentArtifacts::DeploymentSchema.validate!(document, contract)
      end
    end
  end

  def test_authored_validator_rejects_malformed_unknown_nested_and_credential_fields
    assert_failure(/wrong type/) { validate_deployment([]) }
    cases = [
      ->(v) { v['typo'] = true },
      ->(v) { v['effects'][0]['runtime']['typo'] = true },
      ->(v) { v['first_run']['password'] = 'not-for-publication' },
      ->(v) { v['reviewed_against']['application']['commit'] = 'main' },
      ->(v) { v['verification'][1]['method'] = 'POST' },
      ->(v) { v['verification'][1]['body'] = 'not-allowed' },
      ->(v) { v['verification'][1]['headers'] = {'Authorization' => 'not-allowed'} },
      ->(v) { v['verification'][1]['follow_redirects'] = true },
      ->(v) { v['verification'][1]['json'][0]['pointer'] = '/bad~2pointer' },
      ->(v) { v['effects'][0]['complete'] = true },
      ->(v) { v['effects'][0]['condition'] = false }
    ]
    cases.each do |change|
      value = authored
      change.call(value)
      assert_raises(AgentArtifacts::Error) { validate_deployment(value) }
    end
  end

  def test_authored_validator_rejects_bad_ranges_paths_ports_and_references
    cases = {
      'missing file' => [->(v) { v['evidence']['gn-build']['file'] = 'missing/source.sh' }, /file must exist/],
      'bad range' => [->(v) { v['evidence']['gn-build']['end_line'] = 999999 }, /range does not exist/],
      'reversed range' => [->(v) { ref = v['evidence']['gn-build']; ref['start_line'] = ref['end_line'] + 1 }, /range does not exist/],
      'unreviewed source' => [->(v) { v['evidence']['gn-build'].delete('sha256') }, /requires reviewed sha256/],
      'unknown evidence' => [->(v) { v['effects'][0]['evidence'] = ['missing'] }, /unknown evidence/],
      'unknown hook' => [->(v) { v['effects'][0]['hook'] = 'missing_script' }, /unknown hook/],
      'context conflict' => [->(v) { v['effects'][0]['context'] = 'host' }, /context\/phase conflict/],
      'phase conflict' => [->(v) { v['effects'][0]['phase'] = 'update' }, /context\/phase conflict/],
      'primary mismatch' => [->(v) { v['listeners'][0]['port_default'] = 8080 }, /primary port/],
      'unknown listener' => [->(v) { v['verification'][1]['listener'] = 'missing' }, /unknown listener/],
      'unknown input' => [->(v) { v['persistence'][1]['path']['install_input'] = 'var_lxc_typo' }, /unknown install input/],
      'unknown root' => [->(v) { v['backup']['include'] = ['missing'] }, /unknown persistence/],
      'unknown preserve' => [->(v) { v['cleanup']['preserve'] = ['missing'] }, /unknown persistence/],
      'fallback conflict' => [->(v) { v['persistence'][1]['path']['fallback_root'] = 'missing' }, /invalid fallback/],
      'notes mismatch' => [->(v) { v['notes_ref'] = '/lxc/cops/' }, /notes_ref/],
      'duplicate IDs' => [->(v) { v['effects'] << v['effects'][0].dup }, /duplicate IDs/],
      'configuration path' => [->(v) { v['listeners'][0]['configuration']['file'] = 'relative' }, /configuration path/],
      'undeclared prefix' => [->(v) { v['verification'][1]['path_prefix_from'] = 'GLOBNOTES_OTHER' }, /undeclared HTTP prefix/],
      'upstream identity missing' => [->(v) { v['reviewed_against'].delete('application') }, /unknown upstream name/]
    }
    cases.each do |label, (change, message)|
      value = authored
      change.call(value)
      assert_match message, assert_raises(AgentArtifacts::Error, label) { validate_deployment(value) }.message, label
    end
    ['relative', '/a/../b', '/a//b', '/a/', "/a\nb", '/a/$HOME'].each do |path|
      value = authored
      value['persistence'][0]['path']['default'] = path
      assert_failure(/path must be absolute normalized/) { validate_deployment(value) }
    end
    ['http://example.test/', '//example.test/', '/a/../b', '/path?secret=x', '/%2e%2e/x', '/path#fragment'].each do |path|
      value = authored
      value['verification'][1]['path'] = path
      assert_failure(/HTTP path/) { validate_deployment(value) }
    end
    assert deployment_builder.normalized_path?('/var/lib/app state')
    assert deployment_builder.normalized_path?('/')
    assert deployment_builder.http_path?('/asset%20name')
    refute deployment_builder.http_path?('/asset%0aname')
  end

  def test_authored_drift_is_visible_without_losing_guidance
    docs = Marshal.load(Marshal.dump(@loader.documents))
    docs['globnotes'][0]['deployment']['evidence']['gn-build']['sha256'] = '0' * 64
    @loader.instance_variable_set(:@documents, docs)
    summary, sections = deployment_builder.build(globnotes, deployment_variables)
    assert_equal 'needs_review', summary['authored']['status']
    assert_equal 7, sections.values.find { |s| s['section'] == 'persistence' }['items'].size
    assert summary['authored']['warnings'].any? { |s| s.include?('needs review') }
  end

  def test_primary_listener_crosschecks_actual_frontmatter_not_only_catalogue
    docs = Marshal.load(Marshal.dump(@loader.documents))
    docs['globnotes'][0]['port'] = 8080
    @loader.instance_variable_set(:@documents, docs)
    assert_failure(/primary port differs from frontmatter/) { validate_deployment(authored) }
  end

  def test_authored_validator_rejects_cited_service_disagreement
    # A direct unit heredoc has a source span. The Globnotes recipe publishes
    # via gn_unit instead; its AST inventory is not exact-span evidence.
    script = @loader.scripts.find { |row| row['slug'] == 'ollama' }
    file = 'scripts/lxc/ollama.sh'
    lines = @loader.lines(file)
    first = lines.index { |line| line.include?("<< 'EOF' > /etc/systemd/system/ollama.service") } + 1
    last = first + lines.drop(first).index { |line| line.chomp == 'EOF' } + 1
    value = authored.slice('schema_version', 'reviewed_against')
    probe = authored['verification'][0].merge('unit' => 'ollama.service', 'evidence' => ['unit'])
    value['verification'] = [probe]
    value['evidence'] = {'unit' => {'file' => file, 'start_line' => first, 'end_line' => last,
                                   'sha256' => Digest::SHA256.hexdigest(lines[(first - 1)...last].join)}}
    deployment_builder.validate_authored!(value, script, [])
    {'unit' => 'wrong.service', 'manager' => 'openrc'}.each do |key, invalid|
      assert_failure(/service differs/) do
        deployment_builder.validate_authored!(value.merge('verification' => [probe.merge(key => invalid)]), script, [])
      end
    end
  end

  def test_observed_facts_preserve_hook_context_arguments_and_coverage
    items, coverage = deployment_builder.observed('globnotes')
    assert_equal 'partial', coverage['status']
    refute coverage.key?('complete')
    assert_equal %w[package_command service_definition user_command], items.map { |i| i['kind'] }.uniq.sort
    # Main's AST observes the baked recipe body, but the MCP projection does
    # not infer hook reachability for functions outside the literal hook span.
    ast = @loader.asts.fetch('globnotes')
    release_line = ast['source_lines'].index { |line| line.include?('fetch_and_deploy_gh_release globnotes') } + 1
    assert_equal 'gn_download', AgentArtifacts::HookCommands.owner(ast, release_line)['name']
    assert_nil AgentArtifacts::HookCommands.owner(ast, release_line, hooks_only: true)
    assert ast['tokens'].any? { |token| token['kind'] == 'command' && token['start_line'] == release_line }
    service = items.find { |i| i['kind'] == 'service_definition' }
    assert_equal 'globnotes.service', service['name']
    assert_equal 'unknown', service['context']
    assert_equal 'script_inventory', service['evidence_precision']
    refute service.key?('required')
    ollama, = deployment_builder.observed('ollama')
    direct = ollama.find { |i| i['kind'] == 'service_definition' && i['name'] == 'ollama.service' }
    assert_equal 'guest', direct['context']
    assert_equal 'heredoc', direct['evidence_precision']
    assert_includes @loader.lines('scripts/lxc/ollama.sh')[direct['evidence'][0]['start_line'] - 1], '/etc/systemd/system/ollama.service'
    fumadocs, = deployment_builder.observed('fumadocs')
    symbolic = fumadocs.find { |i| i['kind'] == 'service_definition' }
    assert_equal 'heredoc', symbolic.fetch('evidence_precision')
    helper = ollama.find { |i| i['command'] == 'fetch_and_deploy_gh_release' && i['hook'] == 'install_script' }
    assert_equal 'install_script', helper['enclosing_function']
    assert_equal 'unknown', helper['condition']
    assert_equal 'ollama-com', helper['args'][0]['value']
    assert_equal 'symbolic', helper['args'][3]['kind']
    jellyfin, = deployment_builder.observed('jellyfin')
    assert_empty jellyfin.select { |i| i['kind'] == 'service_definition' }, 'empty AST is not service-free installation proof'
    uptime, = deployment_builder.observed('uptimekuma')
    node = uptime.find { |i| i['command'] == 'setup_nodejs' }
    assert_equal({'kind' => 'literal', 'value' => '22'}, node['inputs']['NODE_VERSION'])
  end

  def test_service_evidence_uses_the_unit_heredoc_not_its_drop_in
    source = <<~'BASH'
      #!/usr/bin/env bash
      REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"
      function install_script() {
        cat << 'DROP_IN' > /etc/systemd/system/example.service.d/override.conf
      [Service]
      Restart=always
      DROP_IN
        cat << 'UNIT' > "/etc/systemd/system/example.service" || return $?
      [Service]
      ExecStart=/bin/true
      UNIT
      }
      source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "example" -- "$@"
    BASH

    with_service_fixture(source) do |slug|
      _, sections = deployment_builder.build({'slug' => slug}, [])
      service = sections.fetch("deployment/lxc/#{slug}/effects.json").fetch('items').find { |item| item['name'] == 'example.service' }
      refute_nil service
      assert_equal 'heredoc', service.fetch('evidence_precision')
      assert_equal [[8, 11]], service.fetch('evidence').map { |e| e.values_at('start_line', 'end_line') }
    end
  end

  def test_service_evidence_falls_back_for_non_ascii_recipe_redirect
    source = <<~'BASH'
      #!/usr/bin/env bash
      REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"
      var_lxc_example_recipe=$(cat << 'RECIPE'
      write_units() {
        cat <<é>/etc/systemd/system/example.service
      [Service]
      ExecStart=/bin/true
      é
        cat <<UNIT>/etc/systemd/system/ascii.service
      [Service]
      ExecStart=/bin/true
      UNIT
      }
      RECIPE
      )
      install_script() {
        source /dev/stdin <<< "$var_lxc_example_recipe"
        write_units
      }
      source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "example" -- "$@"
    BASH

    with_service_fixture(source) do |slug|
      ast = @loader.asts.fetch(slug)
      redirect = ast.fetch('tokens').find { |token| token['op'] == '>' && token['start_line'] == 5 }
      line = ast.fetch('source_lines').fetch(4)
      assert_equal line.index('>') + 1, redirect.fetch('start_col')
      refute_equal line.b.index('>') + 1, redirect.fetch('start_col')

      units = deployment_builder.observed_services(slug).to_h { |item| [item.fetch('name'), item] }
      unicode_unit = units.fetch('example.service')
      assert_equal 'script_inventory', unicode_unit.fetch('evidence_precision')
      evidence = unicode_unit.fetch('evidence').fetch(0)
      assert_equal [1, ast.fetch('source_lines').size], evidence.values_at('start_line', 'end_line')
      assert_equal Digest::SHA256.hexdigest(source), evidence.fetch('sha256')
      ascii_unit = units.fetch('ascii.service')
      assert_equal 'heredoc', ascii_unit.fetch('evidence_precision')
      assert_equal [9, 12], ascii_unit.fetch('evidence').fetch(0).values_at('start_line', 'end_line')
    end
  end

  def with_service_fixture(source)
    slug = 'example'
    file = "scripts/lxc/#{slug}.sh"
    Dir.mktmpdir do |root|
      FileUtils.mkdir_p(File.join(root, File.dirname(file)))
      File.write(File.join(root, file), source)
      File.write(File.join(root, '_config.yml'), '')
      extractor = File.join(root, 'extract-ast')
      output, status = Open3.capture2e('go', '-C', File.join(ROOT, 'tools/ast'), 'build', '-o', extractor, '.')
      assert status.success?, output
      output, status = Open3.capture2e(extractor, chdir: root)
      assert status.success?, output
      ast = JSON.parse(File.read(File.join(root, "_ast/lxc/#{slug}.json")))
      @loader.instance_variable_set(:@asts, @loader.asts.merge(slug => ast))
      @loader.instance_variable_set(:@documents, @loader.documents.merge(slug => [{}, '']))
      read_lines = @loader.method(:lines)
      @loader.stub(:lines, ->(path) { path == file ? source.lines : read_lines.call(path) }) { yield slug }
    end
  end

  def test_ollama_observed_inputs_belong_to_helper_command
    items, = deployment_builder.observed('ollama')
    helper = items.find do |fact|
      fact['hook'] == 'update_script' && fact['command'] == 'fetch_and_deploy_gh_release' &&
        fact['args'].first['value'] == 'ollama-rocm'
    end
    refute_nil helper
    assert_equal({'HOME' => {'kind' => 'symbolic', 'value' => '"$stage"'},
                  'FORCE_DEPLOY' => {'kind' => 'literal', 'value' => '1'}}, helper['inputs'])
  end

  def test_observed_helper_inputs_do_not_cross_command_boundaries
    ast = Marshal.load(Marshal.dump(@loader.asts.fetch('cops')))
    line = ast['functions'].find { |f| f['name'] == 'install_script' }['start_line'] + 1
    source = 'NODE_VERSION="20;||" other; NODE_MODULE="mod;|" setup_nodejs'
    ast['source_lines'][line - 1] = source
    ast['tokens'] = [%q{NODE_VERSION="20;||"}, %q{NODE_MODULE="mod;|"}, 'setup_nodejs'].map do |text|
      col = source.index(text) + 1
      {'kind' => text.include?('=') ? 'var-assign' : 'command', 'start_line' => line, 'end_line' => line,
       'start_col' => col, 'end_col' => col + text.size}
    end
    @loader.instance_variable_set(:@asts, @loader.asts.merge('cops' => ast))
    items, = deployment_builder.observed('cops')
    assert_equal({'NODE_MODULE' => {'kind' => 'literal', 'value' => 'mod;|'}}, items.first['inputs'])
    assert_equal [{'kind' => 'literal', 'value' => 'NODE_MODULE=mod;|'}],
                 AgentArtifacts::HookCommands.assignment_words(ast, ast['tokens'].last)
  end

  def test_observed_ignores_prose_and_retains_host_and_update_ownership
    %w[graylog authentik urbackupserver].each do |slug|
      items, coverage = deployment_builder.observed(slug)
      assert_equal 'partial', coverage['status']
      assert items.all? { |i| i['condition'] == 'unknown' && i['evidence'].all? { |e| e['file'] == "scripts/lxc/#{slug}.sh" } }
    end
    ast = Marshal.load(Marshal.dump(@loader.asts['cops']))
    hook = ast['functions'].find { |f| f['name'] == 'post_install_script' }
    line = hook['start_line'] + 1
    ast['source_lines'][line - 1] = 'apt install "literal" "$symbolic"'
    ast['tokens'] = [{'kind' => 'command', 'start_line' => line, 'end_line' => line, 'start_col' => 1, 'end_col' => 4},
                     {'kind' => 'string-sq', 'start_line' => line + 1, 'end_line' => line + 1, 'start_col' => 1, 'end_col' => 4}]
    @loader.instance_variable_set(:@asts, @loader.asts.merge('cops' => ast))
    items, = deployment_builder.observed('cops')
    package = items.find { |i| i['kind'] == 'package_command' }
    assert_equal 'host', package['context']
    assert_equal 'post_install_script', package['hook']
    assert_equal %w[literal literal symbolic], package['args'].map { |a| a['kind'] }
    assert_equal 1, items.count { |i| i['kind'] == 'package_command' }
  end

  def test_argument_decoder_never_executes_or_invents_expansion_values
    args = AgentArtifacts::HookCommands.arguments(%q{ install 'literal $value' "${version}" plain\ word || ignored})
    assert_equal %w[literal literal symbolic literal], args.map { |a| a['kind'] }
    assert_equal 'literal $value', args[1]['value']
    assert_equal 'plain word', args[3]['value']
    assert_equal [{'kind' => 'literal', 'value' => 'install'}], AgentArtifacts::HookCommands.arguments(' install 2>/dev/null')
    args = AgentArtifacts::HookCommands.arguments(' "$(exit 99)" next')
    assert_equal [{'kind' => 'symbolic', 'value' => '"$(exit 99)" next', 'opaque' => true}], args
  end

  def test_argument_decoder_keeps_variable_length_expansions_opaque
    ['"${array[@]}"', '${array[*]}', '"${array[@]:1}"', '"${!array[@]}"', '"$@"', '"${@}"', '$*', '${*}'].each do |expansion|
      tail = "#{expansion} package"
      assert_equal [{'kind' => 'literal', 'value' => 'install'}, {'kind' => 'symbolic', 'value' => tail, 'opaque' => true}],
                   AgentArtifacts::HookCommands.arguments(" install #{tail}")
    end
  end

  def test_argument_decoder_preserves_fixed_and_literal_array_syntax
    args = AgentArtifacts::HookCommands.arguments(%q{ "${array[0]}" "${#array[@]}" "${array[*]}" "$*" '${array[@]}' "\${array[@]}" tail})
    assert_equal [
      {'kind' => 'symbolic', 'value' => '"${array[0]}"'},
      {'kind' => 'symbolic', 'value' => '"${#array[@]}"'},
      {'kind' => 'symbolic', 'value' => '"${array[*]}"'},
      {'kind' => 'symbolic', 'value' => '"$*"'},
      {'kind' => 'literal', 'value' => '${array[@]}'},
      {'kind' => 'literal', 'value' => '${array[@]}'},
      {'kind' => 'literal', 'value' => 'tail'}
    ], args
  end

  def test_framework_artifact_cites_actual_option_sequence_ssh_and_hashes
    artifact = deployment_builder.framework
    assert_equal 'current', artifact['review_status']
    assert_equal %w[setting_up_container network_check update_os install_script motd_ssh setup_lxc cleanup_lxc], artifact['install_sequence']
    assert_equal 8, artifact['source_hashes'].size
    artifact['source_hashes'].each { |path, sha| assert_equal Digest::SHA256.hexdigest(@loader.read(path)), sha }
    line = artifact['onboot']['evidence'][0]['line']
    assert_equal @loader.lines('misc/build.func')[line - 1].strip, artifact['onboot']['option_expression']
    assert artifact['effects'].find { |e| e['id'] == 'root-ssh' }['summary'].include?('does not disable SSH')
    assert artifact['helpers'].key?('setup_nodejs')
    refute artifact['helpers'].key?('setup_deno')
    assert artifact['helpers'].values.flat_map { |h| h['evidence'] }.all? { |e| e.keys.sort == %w[file line] }
    assert artifact['effects'].flat_map { |e| e['evidence'] }.all? { |e| e.keys.sort == %w[file line] }
  end

  def test_framework_source_drift_marks_review_without_breaking_anchors
    @loader = with_source('misc/build.func', "# unrelated insertion\n" + @loader.read('misc/build.func'))
    artifact = deployment_builder.framework
    assert_equal 'needs_review', artifact['review_status']
    assert_equal 8, artifact['source_hashes'].size
  end

  def test_deployment_output_schemas_cover_every_catalogue_script
    contracts = AgentArtifacts::DeploymentSchema.published
    deployments = deployment_builder
    AgentArtifacts::DeploymentSchema.validate!(deployments.framework, contracts['framework-lxc'], 'framework')
    @loader.scripts.each do |script|
      vars = @loader.overrides(script['slug']).map { |v| {'name' => v['name']} }
      summary, sections = deployments.build(script, vars)
      AgentArtifacts::DeploymentSchema.validate!(summary, AgentArtifacts::DeploymentSchema.summary, script['slug'])
      sections.each do |path, document|
        AgentArtifacts::DeploymentSchema.validate!(document, contracts['deployment-section'], path)
        refute JSON.generate(document).include?('"complete":true'), path
        summary['sections'].each_value do |ref|
          assert sections.key?(ref['artifact_path']), path
        end
      end
    end
  end

  def test_jekyll_baseurl_applies_once_to_artifact_links_and_provenance
    ['', '/proxmox'].each do |baseurl|
      Dir.mktmpdir('agent-pages-', ENV.fetch('TMPDIR')) do |out|
        stdout, stderr, status = Open3.capture3('bundle', 'exec', 'jekyll', 'build', '-q', '--baseurl', baseurl,
                                               '--destination', out, chdir: ROOT)
        assert status.success?, stdout + stderr
        manifest = JSON.parse(File.read("#{out}/agent/v1/manifest.json"))
        site_url = "https://scripts-underground.org#{baseurl}"
        assert_equal site_url, manifest['site_url']
        index = JSON.parse(File.read("#{out}/agent/v1/#{manifest['revision']}/index.json"))
        assert_equal site_url + @script.fetch('page'), index['scripts'].find { |item| item['slug'] == 'cops' }['url']
      end
    end
  end

  def assert_manifest_intact(out, old_manifest)
    assert_equal old_manifest, JSON.parse(File.read("#{out}/agent/v1/manifest.json"))
    old_manifest['artifacts'].each do |a|
      assert_equal a['sha256'], Digest::SHA256.file(File.join(out, a['path'])).hexdigest, a['path']
    end
  end

  def test_same_revision_partial_write_leaves_published_snapshot_intact
    Dir.mktmpdir('agent-partial-', ENV.fetch('TMPDIR')) do |out|
      writer = AgentArtifacts::Writer.new(@loader, out, 'https://public.example')
      old = writer.run
      skewed_time = Time.iso8601(old['generated_at']) + 1
      write = File.method(:binwrite)
      partial = ->(path, bytes) { write.call(path, bytes.byteslice(0, 7)); raise IOError, 'partial write' }
      Time.stub(:now, skewed_time) do
        File.stub(:binwrite, partial) do
          assert_raises(IOError) { writer.run }
        end
      end
      assert_manifest_intact(out, old)
    end
  end

  def test_changed_schema_before_manifest_promotion_leaves_old_hashes_valid
    Dir.mktmpdir('agent-schemas-', ENV.fetch('TMPDIR')) do |out|
      writer = AgentArtifacts::Writer.new(@loader, out, 'https://public.example')
      old = writer.run
      schemas = AgentArtifacts::Schemas.all
      schemas.fetch('index')['description'] = 'Changed schema bytes'
      manifest = "#{out}/agent/v1/manifest.json"
      write, rename = File.method(:binwrite), File.method(:rename)
      cut_write = ->(path, bytes) { raise IOError, 'before manifest publication' if path == manifest; write.call(path, bytes) }
      cut_rename = ->(from, to) { raise IOError, 'before manifest publication' if to == manifest; rename.call(from, to) }
      AgentArtifacts::Schemas.stub(:all, schemas) do
        File.stub(:binwrite, cut_write) do
          File.stub(:rename, cut_rename) { assert_raises(IOError) { writer.run } }
        end
      end
      assert_manifest_intact(out, old)
    end
  end
end
