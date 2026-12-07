require 'minitest/autorun'
require 'tmpdir'
require_relative '../agent-artifacts'

class AgentArtifactsTest < Minitest::Test
  ROOT = File.expand_path('../..', __dir__)
  INPUTS = AgentArtifacts::Loader.new(ROOT)

  def setup
    @loader = INPUTS.dup
    @registry = Marshal.load(Marshal.dump(INPUTS.registry))
    @loader.instance_variable_set(:@registry, @registry)
    @script = INPUTS.scripts.find { |s| s['slug'] == 'cops' }.dup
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
    assert_equal({'kind' => 'integer', 'min' => 1, 'max' => 128}, cpu['domain'])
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
    change_assignment('var_cpu') do |assignment, ast|
      assignment['default_is_literal'] = false
      ast['source_lines'][assignment['line'] - 1] = 'var_cpu="${var_cpu:-$(exit 99)}"'
    end
    default = variables.fetch('var_cpu')['default']
    assert_equal 'expression', default['kind']
    assert_equal 'var_cpu="${var_cpu:-$(exit 99)}"', default['value']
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
  end

  def test_enabled_mirrors_omit_disabled_entries
    mirrors = {'github' => {'url' => 'https://example.test/{owner}/{repo}'},
               'codeberg' => {'url' => 'https://other.example/{owner}/{repo}', 'enabled' => false}}
    assert_equal({'github' => {'url' => 'https://example.test/scripts-underground/proxmox'}}, AgentArtifacts.enabled_mirrors(mirrors))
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

  def test_writer_exact_inventory_hashes_source_bytes_and_determinism
    Dir.mktmpdir('agent-artifacts-', ENV.fetch('TMPDIR')) do |out|
      writer = AgentArtifacts::Writer.new(@loader, out, 'https://example.test')
      first = writer.run
      before = Dir.glob("#{out}/agent/v1/**/*").select { |p| File.file?(p) }.to_h { |p| [p, File.binread(p)] }
      second = writer.run
      assert_equal first.reject { |k, _| k == 'generated_at' }, second.reject { |k, _| k == 'generated_at' }
      before.each { |path, bytes| assert_equal bytes, File.binread(path), path unless path.end_with?('/manifest.json') }
      assert_equal first['counts']['lxc'] * 2 + 6, first['artifacts'].size
      assert_equal first['artifacts'].size + 1, before.size
      first['artifacts'].each { |a| assert_equal a['sha256'], Digest::SHA256.file(File.join(out, a['path'])).hexdigest }
      first['counts']['lxc'].times do |i|
        slug = @loader.scripts[i]['slug']
        assert_equal @loader.sources.fetch(slug), File.binread("#{out}/agent/v1/#{first['revision']}/source/lxc/#{slug}.sh")
      end
      index = JSON.parse(File.read("#{out}/agent/v1/#{first['revision']}/index.json"))
      assert index['scripts'].all? { |s| s['url'].start_with?('https://example.test/') }
    end
  end
end
