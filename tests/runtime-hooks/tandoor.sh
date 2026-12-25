#!/usr/bin/env bash
# Native Python consumes the selected version module after controlled builds.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=tandoor
release_components=(tandoor)
release_repos=(TandoorRecipes/recipes)
release_providers=(gh)
release_tags=(v2.0.0)
release_assets=(source.tar.gz)
release_formats=(tarball)

runtime_hooks_model() {
  release_outcomes_model
  setup_nodejs() { printf 'node %s %s\n' "$NODE_VERSION" "$NODE_MODULE" >> "$c/preparation"; }
  setup_uv() { printf 'python %s\n' "$PYTHON_VERSION" >> "$c/preparation"; }
  uv() {
    printf 'uv %s|%s\n' "$*" "$(cat source-tag)" >> "$c/builds"
    case "$*" in
      'venv --clear .venv --python=python3')
        mkdir -p .venv/bin
        ln -s /usr/bin/python3 .venv/bin/python
        ;;
      'pip install -r requirements.txt --python .venv/bin/python') ;;
      *) return 65 ;;
    esac
  }
  yarn() {
    printf 'yarn %s|%s\n' "$*" "$(cat ../source-tag)" >> "$c/builds"
    case "$*" in
      install) ;;
      build) cat ../source-tag > ../staticfiles/compiled-source ;;
      *) return 65 ;;
    esac
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    case "$*" in
      'stop tandoor' | 'reload nginx') ;;
      'start tandoor') cat /opt/tandoor/consumed-version /opt/tandoor/staticfiles/compiled-source > "$c/started-consumer" ;;
      *) return 65 ;;
    esac
  }
}
runtime_hooks_setup() {
  release_outcomes_setup
  for log in builds preparation; do : > "$c/$log"; done
  local path
  for path in config api mediafiles staticfiles; do
    mkdir -p "$c/opt/tandoor/$path"
    printf 'operator %s\n' "$path" > "$c/opt/tandoor/$path/retained"
  done
  mkdir -p "$c/payloads/tandoor/"{vue3,cookbook}
  printf 'ALLOWED_HOSTS=operator.example\nSECRET_KEY=retained\n' > "$c/opt/tandoor/.env"
  printf 'installed source\n' > "$c/opt/tandoor/source-tag"
  printf 'installed consumer\n' > "$c/opt/tandoor/consumed-version"
  printf 'tandoor v2.0.0\n' > "$c/payloads/tandoor/source-tag"
  printf 'controlled dependencies\n' > "$c/payloads/tandoor/requirements.txt"
  cat > "$c/payloads/tandoor/manage.py" << 'PY'
from pathlib import Path
import os
import runpy
import sys


def consume_selected_version():
    arguments = ' '.join(sys.argv[1:])
    assert arguments in ('migrate', 'collectstatic --no-input')
    version = runpy.run_path('cookbook/version_info.py')
    source = Path('source-tag').read_text().strip()
    result = f'{source}|{version["TANDOOR_VERSION"]}|{version["TANDOOR_REF"]}|{version["VERSION_INFO"]}\n'
    with (Path(os.environ['APP_FIXTURE']) / 'builds').open('a') as log:
        log.write(f'python {arguments}|{result}')
    Path('consumed-version').write_text(result)


if __name__ == '__main__':
    consume_selected_version()
PY
  command cp "$c/home/.tandoor" "$c/marker-before"
}
tandoor_state_assert() {
  runtime_hooks_configuration_assert
  local path
  for path in config api mediafiles staticfiles; do
    check "$(cat "$c/opt/tandoor/$path/retained")" "operator $path" "$app/$mode/$variant retained $path"
  done
}
tandoor_selected_assert() {
  tandoor_state_assert
  check "$(cat "$c/opt/tandoor/source-tag")" 'tandoor v2.0.0' "$app/$mode/$variant selected source"
  check "$(cat "$c/started-consumer")" "$(printf 'tandoor v2.0.0|2.0.0|bare-metal|[]\ntandoor v2.0.0')" "$app/$mode/$variant service consumes normalized module and selected frontend"
  check "$(tail -n 2 "$c/builds")" "$(printf 'python migrate|tandoor v2.0.0|2.0.0|bare-metal|[]\npython collectstatic --no-input|tandoor v2.0.0|2.0.0|bare-metal|[]')" "$app/$mode/$variant native Python reads generated metadata for both commands"
  check "$(cat "$c/home/.tandoor")" 2.0.0 "$app/$mode/$variant normalized marker"
  check "$(cat "$c/downloads")" 'https://github.com/TandoorRecipes/recipes/archive/refs/tags/v2.0.0.tar.gz' "$app/$mode/$variant exact selected archive"
  check "$(cat "$c/attempt-latest")" tandoor "$app/$mode/$variant no second latest for build version"
  check "$(cat "$c/services")" "$(printf 'stop tandoor\nstart tandoor\nreload nginx')" "$app/$mode/$variant service order"
}
runtime_hooks_assert() {
  tandoor_state_assert
  if [[ "$expected" == 0 && "$variant" != no-update ]]; then
    tandoor_selected_assert
  else
    check "$(cat "$c/opt/tandoor/source-tag")" 'installed source' "$app/$mode/$variant source unchanged"
    check "$(cat "$c/opt/tandoor/consumed-version")" 'installed consumer' "$app/$mode/$variant consumer unchanged"
    check "$(cmp -s "$c/marker-before" "$c/home/.tandoor" && printf same || printf changed)" same "$app/$mode/$variant marker unchanged"
    local log
    for log in downloads services builds preparation; do check "$(stat -c %s "$c/$log")" 0 "$app/$mode/$variant no $log effects"; done
  fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_retry_assert() {
  tandoor_selected_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant identical frozen retry command"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant fresh retry consumes pending"
}
runtime_hooks_main "$@"
