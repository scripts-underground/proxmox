#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 community-scripts ORG
# Author: MickLesk (CanbiZ)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://runtipi.io/ | Github: https://github.com/runtipi/runtipi

# shellcheck disable=SC2034
# Read by the framework - shellcheck cannot see the caller
APP="Runtipi"

# Bundle-consumed configuration (var_addon_* is baked into update/uninstall
# bundles at install time — hooks may reference these directly)
var_addon_install_path="${var_addon_install_path:-/opt/runtipi}"
var_addon_default_port="${var_addon_default_port:-80}"

function install_script() {
  if [[ "$OS_FAMILY" != "debian" ]]; then
    msg_error "Unsupported OS: ${OS_TYPE} (Debian/Ubuntu only)"
    exit 1
  fi

  if ! command -v docker &> /dev/null; then
    msg_info "Installing Docker"
    DOCKER_SKIP_UPDATES=true setup_docker
    msg_ok "Installed Docker"
  fi
  if ! docker compose version &> /dev/null; then
    msg_error "Docker Compose plugin is not available. Please install it before running this script. Exiting."
    exit 1
  fi
  msg_ok "Docker $(docker --version | cut -d' ' -f3 | tr -d ',') and Docker Compose are available"

  msg_info "Installing Dependencies"
  $STD apt update
  $STD apt install -y openssl
  msg_ok "Installed Dependencies"

  msg_warn "WARNING: This will run an external installer from https://runtipi.io/"
  msg_warn "The following code is NOT maintained or audited by our repository."
  msg_warn "Review: https://raw.githubusercontent.com/runtipi/runtipi/master/scripts/install.sh"
  echo ""
  echo -n "${TAB}Do you want to continue? (y/N): "
  read -r confirm || true
  if [[ ! "${confirm,,}" =~ ^(y|yes)$ ]]; then
    msg_error "Installation cancelled by user"
    exit 1
  fi

  msg_info "Installing ${APP} (this pulls Docker containers)"
  DOCKER_CONFIG_PATH='/etc/docker/daemon.json'
  mkdir -p "$(dirname "$DOCKER_CONFIG_PATH")"
  [[ ! -f "$DOCKER_CONFIG_PATH" ]] && echo -e '{\n  "log-driver": "journald"\n}' > "$DOCKER_CONFIG_PATH"
  curl -fsSL "https://raw.githubusercontent.com/runtipi/runtipi/master/scripts/install.sh" -o /opt/install.sh
  chmod +x /opt/install.sh
  (cd /opt && $STD ./install.sh)
  chmod 660 /opt/runtipi/state/settings.json 2> /dev/null || true
  rm -f /opt/install.sh
  msg_ok "Installed ${APP}"
}

function post_install_script() {
  echo ""
  msg_ok "${APP} installed successfully"
  echo -e "${INFO}${YW}Web UI:${CL} ${BGN}http://${LOCAL_IP}:${var_addon_default_port}${CL}"
  echo -e "${INFO}${YW}Install path:${CL} ${var_addon_install_path}"
  echo -e "${INFO}${YW}Update:${CL} update-${APP_SLUG}   ${YW}Uninstall:${CL} uninstall-${APP_SLUG}"
}

function update_script() {
  if [[ ! -d "$var_addon_install_path" ]]; then
    msg_error "${APP} is not installed. Nothing to update."
    exit 1
  fi

  msg_info "Updating ${APP}"
  (cd "$var_addon_install_path" && $STD ./runtipi-cli update latest)
  msg_ok "Updated ${APP}"
  msg_ok "Updated successfully"
  exit
}

function uninstall_script() {
  # Keep this closure inside the hook: frozen commands serialize only the hook.
  _runtipi_refuse() {
    msg_error "Runtipi teardown: $*"
    return 69
  }

  _runtipi_config() {
    local destination=$1
    shift
    docker compose "$@" config --format json > "$stage/config.raw" || return $?
    # Never print config.raw: interpolated Compose configuration contains secrets.
    jq -e -s '
      def scalar: type == "string" and length > 0 and (test("[\u0000-\u001f\u007f]") | not);
      def name: scalar and test("^[a-zA-Z0-9][a-zA-Z0-9_.-]*$");
      def resources:
        type == "object" and all(to_entries[];
          (.key | scalar) and (.value | type == "object") and
          (.value.name | scalar) and
          (.value | if has("external") then (.external | type == "boolean") else true end));
      if length == 1 and (.[0] |
        type == "object" and (.name | scalar and test("^[a-z0-9][a-z0-9_-]*$")) and
        (.services | type == "object" and length > 0 and all(to_entries[];
          (.key | scalar) and (.value | type == "object") and
          (.value.container_name == null or (.value.container_name | name)))) and
        ((has("networks") | not) or (.networks | resources)) and
        ((has("volumes") | not) or (.volumes | resources)))
      then .[0] | {
        project: .name,
        services: (.services | to_entries | map({service: .key, name: .value.container_name}) | sort_by(.service)),
        networks: ((.networks // {}) | to_entries | map({logical: .key, name: .value.name, external: (.value.external // false)}) | sort_by(.logical)),
        volumes: ((.volumes // {}) | to_entries | map({logical: .key, name: .value.name, external: (.value.external // false)}) | sort_by(.logical))
      } else error("invalid Compose identity") end
    ' "$stage/config.raw" > "$destination" 2> /dev/null || {
      _runtipi_refuse "invalid Compose identity"
      return 69
    }
  }

  _runtipi_scope() {
    local destination=$1 cli_executable cli_root
    _runtipi_config "$stage/addon.json" || return $?
    if [[ "$has_cli" == yes ]]; then
      [[ -f ./runtipi-cli && -x ./runtipi-cli ]] || {
        _runtipi_refuse "unusable runtipi-cli in $root"
        return 69
      }
      cli_executable=$(realpath -e -- ./runtipi-cli) || return $?
      cli_root=${ROOT_FOLDER_HOST:-${cli_executable%/*}}
      cli_root=$(realpath -e -- "$cli_root") || return $?
      [[ "$cli_root" == "$root" ]] || {
        _runtipi_refuse "CLI root $cli_root differs from installation $root"
        return 69
      }
      _runtipi_config "$stage/cli.json" -f "$cli_root/docker-compose.yml" || return $?
    else
      [[ ! -e ./runtipi-cli && ! -L ./runtipi-cli ]] || {
        _runtipi_refuse "runtipi-cli appeared after scope capture"
        return 69
      }
      cp -- "$stage/addon.json" "$stage/cli.json" || return $?
    fi
    jq -e -s '
      if length == 2 and (.[0].project == .[1].project) and
        ([.[].networks[]] | group_by(.name) | all(.[]; (map(.external) | unique | length) == 1))
      then {addon: .[0], cli: .[1], project: .[0].project,
        networks: ([.[].networks[]] | unique), volumes: ([.[].volumes[]] | unique)}
      else error("conflicting Compose ownership") end
    ' "$stage/addon.json" "$stage/cli.json" > "$destination" 2> /dev/null || {
      _runtipi_refuse "CLI/addon Compose project or network ownership conflict"
      return 69
    }
  }

  _runtipi_daemon() {
    docker info --format '{{.ID}}' > "$stage/daemon.raw" || return $?
    jq -Rser 'sub("\n$"; "") | select(length > 0 and (test("[\u0000-\u0020\u007f]") | not))' \
      "$stage/daemon.raw" > "$1" 2> /dev/null || {
      _runtipi_refuse "invalid Docker daemon identity"
      return 69
    }
  }

  _runtipi_list() {
    local kind=$1 destination=$2 pattern='^[0-9a-f]{64}$'
    shift 2
    case "$kind" in
      container) docker container ls --all --quiet --no-trunc "$@" > "$destination.raw" || return $? ;;
      active) docker container ls --quiet --no-trunc "$@" > "$destination.raw" || return $? ;;
      network) docker network ls --quiet --no-trunc "$@" > "$destination.raw" || return $? ;;
      volume)
        pattern='^[a-zA-Z0-9][a-zA-Z0-9_.-]*$'
        docker volume ls --quiet "$@" > "$destination.raw" || return $?
        ;;
      *) return 65 ;;
    esac
    jq -e -R -s --arg pattern "$pattern" '
      split("\n") | if .[-1] == "" then .[:-1] else . end |
      if all(.[]; test($pattern)) and (length == (unique | length))
      then . else error("invalid inventory") end
    ' "$destination.raw" > "$destination.json" 2> /dev/null || {
      _runtipi_refuse "invalid $kind inventory"
      return 69
    }
    jq -r '.[]' "$destination.json" > "$destination" || return $?
  }

  _runtipi_inspect() {
    local kind=$1 identity=$2 destination=$3 template predicate
    case "$kind" in
      container)
        template='{"id":{{json .Id}},"name":{{json .Name}},"status":{{json .State.Status}},"running":{{json .State.Running}},"project":{{json (index .Config.Labels "com.docker.compose.project")}},"service":{{json (index .Config.Labels "com.docker.compose.service")}},"working_dir":{{json (index .Config.Labels "com.docker.compose.project.working_dir")}},"config_files":{{json (index .Config.Labels "com.docker.compose.project.config_files")}},"mounts":[{{range $i, $m := .Mounts}}{{if $i}},{{end}}{"type":{{json $m.Type}},"source":{{json $m.Source}}}{{end}}]}'
        predicate='type == "object" and .id == $identity and (.name | type == "string" and test("^/[a-zA-Z0-9][a-zA-Z0-9_.-]*$")) and (.status | scalar) and (.running | type == "boolean") and all(.project,.service,.working_dir,.config_files; label_value) and (.mounts | type == "array" and all(.[]; type == "object" and (.type | scalar) and (.source | type == "string" and (test("[\u0000-\u001f\u007f]") | not))))'
        ;;
      network)
        template='{"id":{{json .Id}},"name":{{json .Name}},"project":{{json (index .Labels "com.docker.compose.project")}},"logical":{{json (index .Labels "com.docker.compose.network")}}}'
        predicate='type == "object" and (.id | type == "string" and test("^[0-9a-f]{64}$")) and .id == $identity and (.name | scalar) and all(.project,.logical; label_value)'
        ;;
      volume)
        template='{"name":{{json .Name}},"project":{{json (index .Labels "com.docker.compose.project")}},"logical":{{json (index .Labels "com.docker.compose.volume")}}}'
        predicate='type == "object" and .name == $identity and (.name | name) and all(.project,.logical; label_value)'
        ;;
      *) return 65 ;;
    esac
    docker "$kind" inspect --format "$template" "$identity" > "$destination" || return $?
    jq -e -s --arg identity "$identity" '
      def scalar: type == "string" and length > 0 and (test("[\u0000-\u001f\u007f]") | not);
      def name: scalar and test("^[a-zA-Z0-9][a-zA-Z0-9_.-]*$");
      def label_value: . == null or (type == "string" and (test("[\u0000-\u001f\u007f]") | not));
      length == 1 and (.[0] | '"$predicate"')
    ' "$destination" > /dev/null 2>&1 || {
      _runtipi_refuse "invalid $kind inspection for $identity"
      return 69
    }
  }

  _runtipi_owned_container() {
    local record=$1 working_dir identity
    identity=$(jq -r '.id' "$record") || return $?
    jq -e --arg project "$project" '.project == $project and (.service | type == "string" and length > 0) and (.working_dir | type == "string" and startswith("/")) and (.config_files | type == "string" and startswith("/"))' "$record" > /dev/null || {
      _runtipi_refuse "missing/conflicting container provenance for $identity"
      return 69
    }
    working_dir=$(jq -r '.working_dir' "$record") || return $?
    working_dir=$(realpath -e -- "$working_dir") || return $?
    [[ "$working_dir" == "$root" ]] || {
      _runtipi_refuse "container $identity belongs to directory $working_dir"
      return 69
    }
  }

  _runtipi_fixed_names() {
    local phase=$1 name identity actual
    [[ "$has_cli" == yes ]] || return 0
    for name in runtipi runtipi-reverse-proxy runtipi-db runtipi-queue; do
      _runtipi_list container "$stage/fixed" --filter "name=^/$name$" || return $?
      while IFS= read -r identity; do
        _runtipi_inspect container "$identity" "$stage/inspect.json" || return $?
        actual=$(jq -r '.name' "$stage/inspect.json") || return $?
        [[ "$actual" == "/$name" ]] || continue
        if [[ "$phase" != capture ]] || ! grep -Fxq -- "$identity" "$stage/containers"; then
          _runtipi_refuse "fixed-name container $name ($identity) is not absent/owned"
          return 69
        fi
      done < "$stage/fixed"
    done
  }

  _runtipi_external_network() {
    jq -e --arg name "$1" 'any(.networks[]; .name == $name and .external)' "$stage/scope.json" > /dev/null
  }

  _runtipi_resources() {
    local kind=$1 identity name logical external row actual
    local plural="${1}s"
    : > "$stage/$kind.records" || return $?
    _runtipi_list "$kind" "$stage/$kind.project" --filter "label=com.docker.compose.project=$project" || return $?
    # Configured names also catch collisions that the selected label cannot see.
    jq -c --arg key "$plural" '.[$key][]' "$stage/scope.json" > "$stage/configured" || return $?
    cp -- "$stage/$kind.project" "$stage/$kind.identities" || return $?
    while IFS= read -r row; do
      name=$(jq -r '.name' <<< "$row") || return $?
      logical=$(jq -r '.logical' <<< "$row") || return $?
      external=$(jq -r '.external' <<< "$row") || return $?
      _runtipi_list "$kind" "$stage/named" --filter "name=$name" || return $?
      local found=no
      while IFS= read -r identity; do
        _runtipi_inspect "$kind" "$identity" "$stage/inspect.json" || return $?
        actual=$(jq -r '.name' "$stage/inspect.json") || return $?
        [[ "$actual" == "$name" ]] || continue
        found=yes
        if [[ "$external" == false ]]; then
          jq -e --arg project "$project" --arg logical "$logical" '.project == $project and .logical == $logical' "$stage/inspect.json" > /dev/null || {
            _runtipi_refuse "$kind $name has conflicting ownership"
            return 69
          }
        fi
        printf '%s\n' "$identity" >> "$stage/$kind.identities" || return $?
      done < "$stage/named"
      if [[ "$external" == true && "$found" == no ]]; then
        _runtipi_refuse "external $kind $name is missing"
        return 69
      fi
    done < "$stage/configured"
    sort -u "$stage/$kind.identities" > "$stage/$kind.unique" || return $?
    while IFS= read -r identity; do
      _runtipi_inspect "$kind" "$identity" "$stage/inspect.json" || return $?
      name=$(jq -r '.name' "$stage/inspect.json") || return $?
      if grep -Fxq -- "$identity" "$stage/$kind.project"; then
        jq -e --arg project "$project" '.project == $project' "$stage/inspect.json" > /dev/null || {
          _runtipi_refuse "$kind $name has missing/conflicting provenance"
          return 69
        }
        if [[ "$kind" == network ]] && ! _runtipi_external_network "$name"; then
          jq -e '.logical | type == "string" and length > 0' "$stage/inspect.json" > /dev/null || {
            _runtipi_refuse "network $name has missing ownership label"
            return 69
          }
        fi
      fi
      cat -- "$stage/inspect.json" >> "$stage/$kind.records" || return $?
    done < "$stage/$kind.unique"
    jq -s '.' "$stage/$kind.records" > "$stage/$plural.json" || return $?
  }

  _runtipi_bind_consumers() {
    local identity name source resolved
    _runtipi_list active "$stage/active" || return $?
    while IFS= read -r identity; do
      if grep -Fxq -- "$identity" "$stage/containers"; then continue; fi
      _runtipi_inspect container "$identity" "$stage/inspect.json" || return $?
      name=$(jq -r '.name' "$stage/inspect.json") || return $?
      jq -r '.mounts[] | select(.type == "bind") | .source' "$stage/inspect.json" > "$stage/binds" || return $?
      while IFS= read -r source; do
        [[ "$source" == /* ]] || {
          _runtipi_refuse "indeterminate bind source for container $name ($identity)"
          return 69
        }
        resolved=$(realpath -e -- "$source") || return $?
        if [[ "$resolved" == / || "$resolved" == "$root" || "$resolved" == "$root/"* || "$root" == "$resolved/"* ]]; then
          _runtipi_refuse "active container $name ($identity) consumes $source"
          return 69
        fi
      done < "$stage/binds"
    done < "$stage/active"
  }

  _runtipi_recheck() {
    local current_root
    current_root=$(realpath -e -- "$original") || return $?
    [[ "$current_root" == "$root" ]] || {
      _runtipi_refuse "installation path changed"
      return 69
    }
    _runtipi_daemon "$stage/daemon.current" || return $?
    cmp -s -- "$stage/daemon" "$stage/daemon.current" || {
      _runtipi_refuse "Docker daemon changed"
      return 69
    }
    _runtipi_scope "$stage/scope.current" || return $?
    cmp -s -- "$stage/scope.json" "$stage/scope.current" || {
      _runtipi_refuse "Compose identity/ownership changed"
      return 69
    }
  }

  _runtipi_absent() {
    local kind identity name row
    while IFS= read -r identity; do
      _runtipi_list container "$stage/by-id" --filter "id=$identity" || return $?
      if grep -Fxq -- "$identity" "$stage/by-id"; then
        _runtipi_refuse "container $identity survives teardown"
        return 69
      fi
    done < "$stage/containers"
    _runtipi_list container "$stage/current" --filter "label=com.docker.compose.project=$project" || return $?
    if [[ -s "$stage/current" ]]; then
      IFS= read -r identity < "$stage/current" || return $?
      _runtipi_inspect container "$identity" "$stage/inspect.json" || return $?
      name=$(jq -r '.name' "$stage/inspect.json") || return $?
      _runtipi_refuse "project container $name ($identity) survives teardown"
      return 69
    fi
    _runtipi_fixed_names absent || return $?
    jq -c '.[]' "$stage/networks.json" > "$stage/networks.rows" || return $?
    while IFS= read -r row; do
      identity=$(jq -r '.id' <<< "$row") || return $?
      name=$(jq -r '.name' <<< "$row") || return $?
      if _runtipi_external_network "$name"; then continue; fi
      _runtipi_list network "$stage/by-id" --filter "id=$identity" || return $?
      if grep -Fxq -- "$identity" "$stage/by-id"; then
        _runtipi_refuse "network $name ($identity) survives teardown"
        return 69
      fi
    done < "$stage/networks.rows"
    _runtipi_list network "$stage/current" --filter "label=com.docker.compose.project=$project" || return $?
    while IFS= read -r identity; do
      _runtipi_inspect network "$identity" "$stage/inspect.json" || return $?
      name=$(jq -r '.name' "$stage/inspect.json") || return $?
      _runtipi_external_network "$name" || {
        _runtipi_refuse "project network $name ($identity) survives teardown"
        return 69
      }
    done < "$stage/current"
    # Retention is an identity assertion, not just absence of --volumes in argv.
    for kind in network volume; do
      jq -c '.[]' "$stage/${kind}s.json" > "$stage/retained.rows" || return $?
      while IFS= read -r row; do
        name=$(jq -r '.name' <<< "$row") || return $?
        if [[ "$kind" == network ]]; then
          _runtipi_external_network "$name" || continue
          identity=$(jq -r '.id' <<< "$row") || return $?
          _runtipi_list network "$stage/retained" --filter "id=$identity" || return $?
        else
          identity=$name
          _runtipi_list volume "$stage/retained" --filter "name=$identity" || return $?
        fi
        grep -Fxq -- "$identity" "$stage/retained" || {
          _runtipi_refuse "retained $kind $name is missing"
          return 69
        }
        _runtipi_inspect "$kind" "$identity" "$stage/inspect.json" || return $?
        jq -e --argjson before "$row" '. == $before' "$stage/inspect.json" > /dev/null || {
          _runtipi_refuse "retained $kind $name changed identity/ownership"
          return 69
        }
      done < "$stage/retained.rows"
    done
  }

  _runtipi_teardown() {
    local identity
    _runtipi_daemon "$stage/daemon" || return $?
    docker compose version > /dev/null || return $?
    _runtipi_scope "$stage/scope.json" || return $?
    project=$(jq -r '.project' "$stage/scope.json") || return $?
    _runtipi_list container "$stage/containers" --filter "label=com.docker.compose.project=$project" || return $?
    while IFS= read -r identity; do
      _runtipi_inspect container "$identity" "$stage/inspect.json" || return $?
      _runtipi_owned_container "$stage/inspect.json" || return $?
    done < "$stage/containers"
    _runtipi_fixed_names capture || return $?
    _runtipi_resources network || return $?
    _runtipi_resources volume || return $?
    _runtipi_bind_consumers || return $?
    _runtipi_recheck || return $?
    if [[ "$has_cli" == yes ]]; then
      msg_info "Stopping ${APP}"
      $STD ./runtipi-cli stop || return $?
      _runtipi_absent || return $?
      msg_ok "Stopped ${APP}"
      _runtipi_recheck || return $?
    fi
    msg_info "Removing Docker containers"
    $STD docker compose down --remove-orphans || return $?
    _runtipi_absent || return $?
    _runtipi_list_compose_ps || return $?
    msg_ok "Removed Docker containers"
    _runtipi_recheck || return $?
    _runtipi_absent || return $?
    _runtipi_bind_consumers || return $?
  }

  _runtipi_list_compose_ps() {
    docker compose ps --all --quiet > "$stage/compose-ps" || return $?
    [[ ! -s "$stage/compose-ps" ]] || {
      _runtipi_refuse "Compose still reports containers for $project"
      return 69
    }
  }

  _runtipi_uninstall() (
    local original=$1 root stage project='' has_cli=no status=0 cleanup_status=0 tool
    case "$original" in /*) ;; *) original="$PWD/$original" ;; esac
    [[ -d "$original" && -r "$original" && -x "$original" ]] || {
      _runtipi_refuse "missing/unusable installation directory $original"
      return 69
    }
    for tool in docker jq realpath; do
      command -v "$tool" > /dev/null || {
        msg_error "Runtipi teardown requires $tool"
        return 127
      }
    done
    root=$(realpath -e -- "$original") || return $?
    [[ "$root" != / ]] || {
      _runtipi_refuse "installation cannot be root"
      return 69
    }
    cd -- "$root" || return $?
    if [[ -e ./runtipi-cli || -L ./runtipi-cli ]]; then
      [[ -f ./runtipi-cli && -x ./runtipi-cli ]] || {
        _runtipi_refuse "unusable runtipi-cli in $root"
        return 69
      }
      has_cli=yes
    fi
    # A sibling stage cannot be deleted with the deployment, even with in-tree TMPDIR.
    stage=$(TMPDIR="${root%/*}" _tools_stage_dir runtipi-uninstall) || return $?
    _runtipi_teardown || status=$?
    _deploy_remove_owned_trees "$stage" || {
      cleanup_status=$?
      msg_error "Runtipi observation stage retained at $stage (cleanup status $cleanup_status)"
    }
    [[ "$status" == 0 ]] || return "$status"
    [[ "$cleanup_status" == 0 ]] || return "$cleanup_status"
    _deploy_remove_owned_trees "$original" || return $?
  )

  msg_info "Uninstalling ${APP}"
  _runtipi_uninstall "$var_addon_install_path" || return $?
  msg_ok "${APP} has been uninstalled"
}

# Addons run inside arbitrary containers that may lack curl — ensure the
# transport before sourcing the framework (everything else is bootstrapped
# by install.func from this point on)
if ! command -v curl > /dev/null 2>&1; then
  if [[ -f /etc/alpine-release ]]; then
    apk update &> /dev/null && apk add --no-cache curl &> /dev/null
  else
    apt-get update &> /dev/null && apt-get install -y curl &> /dev/null
  fi
fi
command -v curl > /dev/null 2>&1 || {
  echo "FATAL: curl is required and could not be installed" >&2
  exit 1
}

# framework bootstrap
# shellcheck disable=SC1090
# Dynamic URL resolved at runtime - shellcheck cannot follow
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/addon_lxc") --script-id runtipi -- "$@"
