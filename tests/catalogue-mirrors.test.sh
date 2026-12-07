#!/usr/bin/env bash
set -euo pipefail
ROOT=$(realpath "$(dirname "${BASH_SOURCE[0]}")/..")
: "${TMPDIR:?provide disk-backed TMPDIR inside the assigned guest}"
case "$(realpath -e "$TMPDIR")" in /tmp | /tmp/*) exit 1 ;; esac
case "$(findmnt -rn -T "$TMPDIR" -o FSTYPE)" in '' | tmpfs | ramfs) exit 1 ;; esac
[[ "${SU_TEST_GUARD_ONLY:-0}" != 1 ]] || exit 0

ruby -r "$ROOT/tools/regen-scripts-json.rb" -r tmpdir << 'RUBY'
Dir.mktmpdir('catalogue-mirrors-') do |root|
  data = File.join(root, '_data')
  Dir.mkdir(data)
  config = File.join(data, 'mirrors.yml')
  url = 'https://example.invalid/{owner}/{repo}/raw/main'
  default_mirrors = load_mirrors(root)
  abort 'missing defaults' unless default_mirrors.keys == %w[github codeberg]

  File.write(config, "codeberg:\n  enabled: false\n  url: #{url}\n")
  abort 'disabled mirror was not filtered' unless load_mirrors(root) == default_mirrors.slice('github')

  File.write(config, "codeberg:\n  enabled: true\n  url: #{url}\n")
  abort 'enabled mirror was not retained' unless load_mirrors(root) == default_mirrors.merge('codeberg' => { 'enabled' => true, 'url' => url })
end
puts 'PASS disabled mirrors are omitted and can be re-enabled'
RUBY
