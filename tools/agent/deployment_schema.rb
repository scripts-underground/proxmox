# The authored contract is also the published draft-07 schema. This small
# validator handles precisely the vocabulary used here, without a runtime gem.
module AgentArtifacts
  module DeploymentSchema
    def self.object(properties, required = properties.keys)
      {'type' => 'object', 'properties' => properties, 'required' => required, 'additionalProperties' => false}
    end

    def self.array(items, nonempty: false)
      {'type' => 'array', 'items' => items}.merge(nonempty ? {'minItems' => 1} : {})
    end

    def self.string(pattern = nil)
      {'type' => 'string', 'minLength' => 1}.merge(pattern ? {'pattern' => pattern} : {})
    end

    def self.enum(*values)
      {'enum' => values}
    end

    def self.upstream_name
      string('^[a-z0-9][a-z0-9._-]*$')
    end

    def self.upstream_identity
      {'repo' => string('^https://[^/?#@]+/[^?#]+$'),
       'commit' => string('^[a-f0-9]{40}$'), 'version' => string}
    end

    def self.evidence_reference
      object({'file' => string, 'start_line' => {'type' => 'integer', 'minimum' => 1},
              'end_line' => {'type' => 'integer', 'minimum' => 1}, 'repository' => upstream_name,
              'sha256' => string('^[a-f0-9]{64}$')}, %w[file start_line end_line])
    end

    def self.evidence_map
      {'type' => 'object', 'minProperties' => 1, 'additionalProperties' =>
        {'oneOf' => [evidence_reference, array(evidence_reference, nonempty: true)]}}
    end

    def self.common
      {'id' => string('^[a-z0-9]+(-[a-z0-9]+)*$'), 'evidence' => array(string, nonempty: true)}
    end

    def self.authored
      env = string('^[A-Z][A-Z0-9_]*$')
      refs = array(string, nonempty: true)
      effect = object(common.merge(
        'kind' => enum('runtime', 'build', 'install', 'update', 'uninstall'),
        'context' => enum('host', 'guest', 'unknown'), 'phase' => enum('install', 'update', 'uninstall', 'unknown'),
        'hook' => string, 'condition' => string, 'summary' => string,
        'runtime' => object({'name' => string, 'version_policy' => enum('release_source_pin', 'explicit', 'project_requirement', 'moving', 'unknown'),
                             'reviewed_version' => string, 'used_for' => array(enum('build', 'runtime'), nonempty: true)}, %w[name version_policy used_for])
      ), %w[id kind context phase hook condition summary evidence])
      listener = object(common.merge(
        'protocol' => enum('http', 'https', 'tcp', 'udp'), 'primary' => {'type' => 'boolean'},
        'bind_default' => string, 'port_default' => {'type' => 'integer', 'minimum' => 1, 'maximum' => 65535},
        'configuration' => object({'file' => string, 'host_key' => env, 'port_key' => env, 'prefix_key' => env}, ['file']),
        'condition' => string
      ), %w[id protocol primary bind_default port_default condition evidence])
      probe_common = common.merge('context' => enum('guest'), 'intent' => enum('read_only'), 'condition' => string)
      # RFC 6901 uses the empty pointer to select the whole document.
      predicate_common = {'pointer' => {'type' => 'string', 'pattern' => '^(/([^~]|~[01])*)*$'}}
      scalar = {'type' => %w[string number boolean null]}
      predicate = {'oneOf' => [
        object(predicate_common.merge('op' => enum('equals_expected'), 'expected_from' => enum('selected_release.version', 'selected_release.commit'))),
        object(predicate_common.merge('op' => enum('type'), 'value' => enum('boolean', 'string', 'number', 'null'))),
        object(predicate_common.merge('op' => enum('equals'), 'value' => scalar))
      ]}
      probe = {'oneOf' => [
        object(probe_common.merge('kind' => enum('service_status'), 'manager' => enum('systemd', 'openrc'),
                                  'unit' => string, 'expected' => object({'active' => enum('active', 'inactive'),
                                                                        'enabled' => enum('enabled', 'disabled')}, ['active'])),
               %w[id kind context intent manager unit expected evidence]),
        object(probe_common.merge('kind' => enum('http_get'), 'method' => enum('GET'), 'listener' => string,
                                  'path' => string, 'path_prefix_from' => env, 'authentication' => enum('not_required'),
                                  'expected_status' => {'type' => 'integer', 'minimum' => 100, 'maximum' => 599},
                                  'json' => array(predicate)),
               %w[id kind context intent method listener path authentication expected_status evidence])
      ]}
      root = object(common.merge(
        'path' => object({'default' => string, 'override_env' => env, 'install_input' => string('^var_[a-z0-9_]+$'),
                          'fallback_root' => string, 'fallback_relative' => string}, ['default']),
        'role' => enum('essential', 'rebuildable_with_caveat', 'release_artifacts', 'installer_bookkeeping', 'temporary'),
        'sensitive' => {'type' => 'boolean'}, 'backup' => enum('required', 'operator_choice', 'deployment_recovery', 'not_required'),
        'contents' => string
      ), %w[id path role backup contents evidence])
      object({
        'schema_version' => enum(1),
        'reviewed_against' => object({
          'installer_commit' => string('^[a-f0-9]{40}$'),
          'application' => object(upstream_identity),
          'upstreams' => array(object(upstream_identity.merge('name' => upstream_name, 'tag' => string),
                                      %w[name repo commit]), nonempty: true)
        }, ['installer_commit']),
        'notes_ref' => string, 'evidence' => evidence_map,
        'effects' => array(effect), 'listeners' => array(listener),
        'first_run' => object({'condition' => string, 'setup_required' => {'type' => 'boolean'},
                               'default_password' => enum('not_provisioned'), 'action' => string, 'evidence' => refs}),
        'verification' => array(probe), 'persistence' => array(root),
        'backup' => object({'include' => refs, 'consistency' => string, 'additional' => string, 'evidence' => refs}),
        'cleanup' => object({'automatic' => enum(false), 'preserve' => refs, 'guidance' => string, 'evidence' => refs}),
        'unknowns' => array(string)
      }, %w[schema_version reviewed_against evidence])
    end

    def self.summary
      descriptor = object({'artifact_path' => string, 'total' => {'type' => 'integer', 'minimum' => 0}})
      object({
        'authored' => object({'status' => enum('not_authored', 'current', 'needs_review'),
                              'reviewed_against' => authored['properties']['reviewed_against'],
                              'runtimes' => array(authored['properties']['effects']['items']['properties']['runtime']),
                              'warnings' => array(string)}, ['status']),
        'observed' => object({'status' => enum('partial'), 'counts' => {'type' => 'object', 'additionalProperties' => {'type' => 'integer', 'minimum' => 1}}}),
        'framework' => object({'artifact_path' => enum('framework/lxc.json')}),
        'sections' => object(%w[effects verification persistence].to_h { |s| [s, descriptor] }, ['effects']),
        'conflicts' => array(string)
      })
    end

    def self.published
      local_ref = object(evidence_reference['properties'].merge(
        'sha256' => string('^[a-f0-9]{64}$'), 'review_status' => enum('current', 'needs_review', 'pinned_source_review_only'),
        'repo' => string, 'commit' => string('^[a-f0-9]{40}$'), 'url' => string
      ), %w[file start_line end_line review_status])
      observed_ref = object({'file' => string, 'start_line' => {'type' => 'integer'}, 'end_line' => {'type' => 'integer'},
                             'sha256' => string('^[a-f0-9]{64}$')})
      arg = object({'kind' => enum('literal', 'symbolic'), 'value' => {'type' => 'string'}, 'opaque' => enum(true)}, %w[kind value])
      observed = object({
        'id' => string, 'origin' => enum('observed'),
        'kind' => enum('runtime_helper_call', 'package_command', 'service_definition', 'user_command'),
        'context' => enum('host', 'guest', 'unknown'), 'phase' => enum('install', 'update', 'uninstall', 'unknown'),
        'hook' => {'type' => %w[string null]}, 'enclosing_function' => {'type' => %w[string null]}, 'condition' => enum('unknown'),
        'command' => string, 'args' => array(arg), 'helper_ref' => string,
        'inputs' => {'type' => 'object', 'additionalProperties' => arg},
        'manager' => enum('systemd', 'openrc'), 'name' => string, 'path' => arg, 'user' => arg,
        'evidence_precision' => enum('heredoc', 'script_inventory'), 'evidence' => array(observed_ref, nonempty: true)
      }, %w[id origin kind context phase hook enclosing_function condition args evidence])
      properties = authored['properties']
      coverage = object({'status' => enum('partial'), 'basis' => string, 'kinds' => array(string), 'opacity' => array(string),
                          'unexpanded_helpers' => array(string)})
      section_schemas = %w[effects verification persistence].map do |section|
        row = properties[section]['items']
        authored_row = if row['oneOf']
          {'oneOf' => row['oneOf'].map { |r| r.merge('properties' => r['properties'].merge('origin' => enum('authored')), 'required' => r['required'] + ['origin']) }}
        else
          row.merge('properties' => row['properties'].merge('origin' => enum('authored')), 'required' => row['required'] + ['origin'])
        end
        extra = {'effects' => %w[listeners unknowns notes_ref reviewed_against], 'verification' => %w[first_run unknowns notes_ref],
                 'persistence' => %w[backup cleanup unknowns notes_ref]}.fetch(section).to_h { |key| [key, properties[key]] }
        object({
          'schema_version' => enum(1), 'section' => enum(section),
          'items' => array(section == 'effects' ? {'oneOf' => [authored_row, observed]} : authored_row),
          'evidence' => {'type' => 'object', 'additionalProperties' => array(local_ref, nonempty: true)},
          'authored_status' => enum('not_authored', 'current', 'needs_review'), 'coverage' => coverage
        }.merge(extra), %w[schema_version section items evidence authored_status] + (section == 'effects' ? ['coverage'] : []))
      end
      point_ref = object({'file' => string, 'line' => {'type' => 'integer', 'minimum' => 1}})
      helper = object({'summary' => string, 'inputs' => array(string), 'evidence' => array(point_ref, nonempty: true)})
      framework = object({
        'schema_version' => enum(1), 'type' => enum('lxc'), 'execution_context' => enum('run as root on the Proxmox host'),
        'coverage' => object({'status' => enum('partial'), 'opacity' => array(string)}),
        'install_sequence' => array(string, nonempty: true),
        'effects' => array(object({'id' => string, 'context' => enum('host', 'guest'), 'phase' => enum('install'),
                                   'condition' => string, 'summary' => string, 'evidence' => array(point_ref, nonempty: true)})),
        'helpers' => {'type' => 'object', 'additionalProperties' => helper},
        'source_hashes' => {'type' => 'object', 'additionalProperties' => string('^[a-f0-9]{64}$')},
        'onboot' => object({'option_expression' => string, 'summary' => string, 'input' => enum('var_onboot'), 'default' => enum('1'),
                            'evidence' => array(object({'file' => string, 'line' => {'type' => 'integer', 'minimum' => 1}}))}, %w[option_expression summary evidence]),
        'review_status' => enum('current', 'needs_review')
      })
      {'deployment-authored' => authored, 'deployment-section' => {'oneOf' => section_schemas}, 'framework-lxc' => framework}
    end

    # Error messages deliberately do not echo authored values (no secret channel).
    def self.validate!(value, schema, at = 'deployment')
      if schema['oneOf']
        matches = schema['oneOf'].count { |choice| matches?(value, choice) }
        raise Error, "#{at}: invalid variant (unknown fields or malformed record)" unless matches == 1
      end
      schema.fetch('allOf', []).each { |contract| validate!(value, contract, at) }
      if schema['if'] && schema['then'] && matches?(value, schema['if'])
        validate!(value, schema['then'], at)
      end
      types = {'object' => Hash, 'array' => Array, 'string' => String, 'integer' => Integer,
               'number' => Numeric, 'boolean' => [TrueClass, FalseClass], 'null' => NilClass}
      if schema['type'] && !Array(schema['type']).any? { |t| Array(types.fetch(t)).any? { |klass| value.is_a?(klass) } }
        raise Error, "#{at}: wrong type"
      end
      raise Error, "#{at}: invalid enum" if schema['enum'] && !schema['enum'].include?(value)
      raise Error, "#{at}: unexpected constant" if schema.key?('const') && schema['const'] != value
      if value.is_a?(Hash)
        properties = schema.fetch('properties', {})
        missing = schema.fetch('required', []) - value.keys
        raise Error, "#{at}: missing fields #{missing.join(', ')}" unless missing.empty?
        unknown = value.keys - properties.keys
        raise Error, "#{at}: unknown fields #{unknown.join(', ')}" if schema['additionalProperties'] == false && !unknown.empty?
        raise Error, "#{at}: empty object" if schema['minProperties'] && value.size < schema['minProperties']
        value.each do |key, item|
          contract = properties[key] || schema['additionalProperties']
          validate!(item, contract, "#{at}/#{key}") if contract.is_a?(Hash)
        end
      elsif value.is_a?(Array)
        raise Error, "#{at}: empty array" if schema['minItems'] && value.size < schema['minItems']
        raise Error, "#{at}: duplicate items" if schema['uniqueItems'] && value.uniq.size != value.size
        value.each_with_index { |item, i| validate!(item, schema['items'], "#{at}/#{i}") } if schema['items']
      elsif value.is_a?(String)
        raise Error, "#{at}: empty string" if schema['minLength'] && value.size < schema['minLength']
        if schema['pattern']
          match = Regexp.new(schema['pattern']).match(value)
          raise Error, "#{at}: invalid format" unless match && match.begin(0).zero? && match.end(0) == value.length
        end
      elsif value.is_a?(Numeric)
        raise Error, "#{at}: below minimum" if schema['minimum'] && value < schema['minimum']
        raise Error, "#{at}: above maximum" if schema['maximum'] && value > schema['maximum']
      end
      true
    end

    def self.matches?(value, schema)
      validate!(value, schema)
    rescue Error
      false
    end
  end
end
