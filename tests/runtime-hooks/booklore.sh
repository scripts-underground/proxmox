#!/usr/bin/env bash
# Selected source, native yq output and the modeled compiler's artifact must agree.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/release-outcomes.sh"
app=booklore
release_components=(booklore)
release_repos=(booklore-app/BookLore)
release_providers=(gh)
release_tags=(v2.0.0)
release_assets=(source.tar.gz)
release_formats=(tarball)

runtime_hooks_model() {
  release_outcomes_model
  setup_java() { printf 'java %s\n' "$JAVA_VERSION" >> "$c/preparation"; }
  setup_nodejs() { printf 'node %s\n' "$NODE_VERSION" >> "$c/preparation"; }
  setup_mariadb() { printf 'existing mariadb setup\n' >> "$c/preparation"; }
  setup_yq() {
    # Keep the metadata writer real. The guest must provide Mike Farah yq.
    command -v yq > /dev/null || return 69
    printf 'native yq\n' >> "$c/preparation"
  }
  npm() {
    printf 'npm %s|%s\n' "$*" "$(cat ../source-tag)" >> "$c/builds"
    if [[ "$*" == 'run build --configuration=production' ]]; then
      mkdir -p dist/booklore/browser
      cat ../source-tag > dist/booklore/browser/index.html
    fi
    return 0
  }
  systemctl() {
    printf '%s\n' "$*" >> "$c/services"
    printf 'service %s\n' "$*" >> "$c/events"
    case "$*" in
      'stop booklore' | daemon-reload) ;;
      'is-active --quiet nginx') return 3 ;;
      'start booklore') cat /opt/booklore/dist/app.jar > "$c/started-consumer" ;;
      *) return 65 ;;
    esac
  }
}
booklore_copy_yq() {
  local executable
  executable=$(type -P yq) || {
    printf 'Booklore fixture requires native Mike Farah yq in the guest\n' >&2
    return 69
  }
  "$executable" --version | grep -q 'mikefarah/yq/' || return 69
  # /usr/local is isolated by the cold harness; retain this actual executable there.
  command cp -p "$executable" "$c/local/bin/yq"
}
runtime_hooks_setup() {
  release_outcomes_setup
  booklore_copy_yq
  for log in preparation builds; do : > "$c/$log"; done
  mkdir -p "$c/opt/booklore/dist" "$c/opt/booklore/booklore-api/src/main/resources" "$c/opt/booklore_storage" \
    "$c/payloads/booklore/booklore-ui" "$c/payloads/booklore/booklore-api/src/main/resources"
  printf 'installed booklore\n' > "$c/opt/booklore/source-tag"
  printf 'installed jar\n' > "$c/opt/booklore/dist/app.jar"
  printf 'app:\n  version: "1.0.0"\n' > "$c/opt/booklore/booklore-api/src/main/resources/application.yaml"
  printf 'booklore v2.0.0\n' > "$c/payloads/booklore/source-tag"
  printf 'app:\n  version: "archive-placeholder"\n  unrelated: retained\n' > "$c/payloads/booklore/booklore-api/src/main/resources/application.yaml"
  cat > "$c/payloads/booklore/booklore-api/gradlew" << 'SH'
#!/usr/bin/env bash
set -euo pipefail
booklore_compile() {
  [[ "$*" == 'clean build -x test --no-daemon' ]] || return 65
  printf 'gradle %s\n' "$*" >> "$APP_FIXTURE/builds"
  mkdir -p build/libs
  {
    cat ../source-tag
    yq eval -r '.app.version' src/main/resources/application.yaml
    cat src/main/resources/static/index.html
  } > build/libs/booklore-api-fixture.jar
}
booklore_compile "$@"
SH
  chmod 0755 "$c/payloads/booklore/booklore-api/gradlew"
  printf 'SERVER_PORT=80\nOPERATOR=retained\n' > "$c/opt/booklore_storage/.env"
  printf '[Service]\nExecStart=/usr/bin/java -XX:+UseG1GC -XX:+UseStringDeduplication -XX:+UseCompactObjectHeaders -jar /opt/booklore/dist/app.jar\n' > "$c/etc/systemd/system/booklore.service"
  command cp "$c/opt/booklore_storage/.env" "$c/config-before"
  command cp "$c/etc/systemd/system/booklore.service" "$c/unit-before"
  command cp "$c/home/.booklore" "$c/marker-before"
}
booklore_state_assert() {
  check "$(cmp -s "$c/config-before" "$c/opt/booklore_storage/.env" && printf same || printf changed)" same "$app/$mode/$variant existing external config retained"
  check "$(cmp -s "$c/unit-before" "$c/etc/systemd/system/booklore.service" && printf same || printf changed)" same "$app/$mode/$variant existing unit retained"
}
booklore_selected_assert() {
  booklore_state_assert
  check "$(cat "$c/opt/booklore/source-tag")" 'booklore v2.0.0' "$app/$mode/$variant selected source bytes"
  check "$(yq eval -r '.app.version' "$c/opt/booklore/booklore-api/src/main/resources/application.yaml")" 2.0.0 "$app/$mode/$variant actual YAML uses selected normalized version"
  check "$(yq eval -r '.app.unrelated' "$c/opt/booklore/booklore-api/src/main/resources/application.yaml")" retained "$app/$mode/$variant unrelated YAML retained"
  check "$(cat "$c/started-consumer")" "$(printf 'booklore v2.0.0\n2.0.0\nbooklore v2.0.0')" "$app/$mode/$variant served artifact agrees with source YAML and frontend"
  check "$(cmp -s "$c/started-consumer" "$c/opt/booklore/dist/app.jar" && printf same || printf changed)" same "$app/$mode/$variant service consumes published artifact"
  check "$(cat "$c/home/.booklore")" 2.0.0 "$app/$mode/$variant matching selected marker"
  check "$(cat "$c/downloads")" 'https://github.com/booklore-app/BookLore/archive/refs/tags/v2.0.0.tar.gz' "$app/$mode/$variant exact raw archive"
  check "$(cat "$c/attempt-latest")" booklore "$app/$mode/$variant build does not request moving latest metadata"
  check "$(grep -cxF 'https://api.github.com/repos/booklore-app/BookLore/releases/tags/v2.0.0' "$c/requests" || true)" 1 "$app/$mode/$variant deployment requests checked raw tag"
  check "$(cat "$c/builds")" "$(printf 'npm ci --force|booklore v2.0.0\nnpm run build --configuration=production|booklore v2.0.0\ngradle clean build -x test --no-daemon')" "$app/$mode/$variant selected frontend then backend compilation"
  check "$(cat "$c/preparation")" "$(printf 'java 25\nnode 24\nexisting mariadb setup\nnative yq')" "$app/$mode/$variant existing due-only preparation retained"
  check "$(cat "$c/services")" "$(printf 'stop booklore\nis-active --quiet nginx\ndaemon-reload\nstart booklore')" "$app/$mode/$variant service sequence retained"
  check "$(test -d "$c/opt/booklore_bak" && printf retained || printf retired)" retired "$app/$mode/$variant successful backup retirement"
}
runtime_hooks_assert() {
  booklore_state_assert
  if [[ "$expected" == 0 && "$variant" != no-update ]]; then
    booklore_selected_assert
  else
    check "$(cat "$c/opt/booklore/source-tag")" 'installed booklore' "$app/$mode/$variant prior source unchanged"
    check "$(cat "$c/opt/booklore/dist/app.jar")" 'installed jar' "$app/$mode/$variant prior artifact unchanged"
    check "$(cat "$c/opt/booklore/booklore-api/src/main/resources/application.yaml")" "$(printf 'app:\n  version: "1.0.0"')" "$app/$mode/$variant prior build metadata unchanged"
    check "$(cmp -s "$c/marker-before" "$c/home/.booklore" && printf same || printf changed)" same "$app/$mode/$variant marker unchanged"
    local log
    for log in downloads services builds preparation; do check "$(stat -c %s "$c/$log")" 0 "$app/$mode/$variant no $log effects"; done
    if [[ "$expected" != 0 ]]; then check "$(cat "$c/state/$pending_key")" normal "$app/$mode/$variant error retains pending"; fi
  fi
  sha256sum "$c/local/sbin/update" > "$c/updater-before-retry"
}
runtime_hooks_retry_assert() {
  booklore_selected_assert
  check "$(sha256sum "$c/local/sbin/update")" "$(cat "$c/updater-before-retry")" "$app/$mode/$variant retry uses identical frozen updater"
  check "$(grep -c 'redoing it' "$c/retry-output" || true)" 1 "$app/$mode/$variant fresh retry consumes pending"
}
runtime_hooks_main "$@"
