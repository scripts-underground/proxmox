#!/usr/bin/env bash
# Cold generated uninstall; only Docker/CLI outcomes are modeled. Files, mounts,
# scope parsing, removal and success-only command retirement use their real owners.
# shellcheck disable=SC2034,SC2154
set -euo pipefail
source "$(dirname "${BASH_SOURCE[0]}")/../lib/runtime-hooks/harness.sh"
app=runtipi
script_type=addon
variants=()
hook_paths=()

runtime_hooks_command_digest() {
  sha256sum "$c/local/sbin/update" "$c/local/sbin/uninstall" "$c/addons/runtipi"
  readlink -- "$c/aliases/update" "$c/aliases/uninstall"
}

runtime_hooks_installation_digest() (
  set -o pipefail
  tar --sort=name --format=gnu --mtime=@0 -cf - -C "$1" . | sha256sum
)

runtime_hooks_model() {
  msg_info() { printf 'info %s\n' "$*"; }
  msg_ok() { printf 'ok %s\n' "$*"; }
  msg_error() { printf 'error %s\n' "$*" >&2; }
  msg_warn() { printf 'warn %s\n' "$*" >&2; }
  export PATH="$c/bin:$PATH"
  if [[ "$APP_FAULT" == project-env ]]; then export COMPOSE_PROJECT_NAME=chosen_project; fi
  if [[ "$APP_FAULT" == cli-root ]]; then export ROOT_FOLDER_HOST="$c/outside"; fi
  if [[ "$APP_FAULT" == matching-root ]]; then export ROOT_FOLDER_HOST=.; fi
  command() {
    if [[ "${1:-}" == -v ]]; then
      case "$APP_FAULT:${2:-}" in missing-docker:docker | missing-jq:jq | missing-realpath:realpath) return 1 ;; esac
    fi
    builtin command "$@"
  }
  rm() {
    if [[ "$#" == 3 && "$1" == -rf && "$2" == -- && "$3" == "$var_addon_install_path" ]]; then
      printf '%s\0' "$@" > "$c/removal.argv"
      printf 'remove-installation\n' >> "$c/order"
      [[ "$APP_FAULT" != remove ]] || return 49
    fi
    command rm "$@"
  }
  case "$APP_FAULT" in
    mount | mount-alias | mount-dot | mount-dot-dot) mount --bind "$c/outside" "$var_addon_install_path/mounted" ;;
  esac
  if [[ ! -f "$c/commands.before" ]]; then runtime_hooks_command_digest > "$c/commands.before"; fi
}

runtime_hooks_runtipi_setup() {
  mkdir -p "$c"/{bin,tmp,outside,volumes} "$c/installation with spaces"/{data,mounted}
  printf 'persistent data\n' > "$c/installation with spaces/data/sentinel"
  printf 'PRIVATE_CONFIG_SENTINEL=never-log-me\n' > "$c/installation with spaces/.env"
  printf 'services: {}\n# Compose model input, not a native deployment\n' > "$c/installation with spaces/docker-compose.yml"
  printf 'outside state\n' > "$c/outside/sentinel"
  printf 'owned named volume bytes\n' > "$c/volumes/chosen_project_data"
  printf 'external volume bytes\n' > "$c/volumes/shared-volume"
  install_operand="$c/installation with spaces"
  case "$fault" in
    mount-alias)
      ln -s "$c" "$c/install-parent"
      install_operand="$c/install-parent/installation with spaces"
      ;;
    mount-dot) install_operand="$c/./installation with spaces" ;;
    mount-dot-dot)
      mkdir -p "$c/nested/child"
      ln -s "$c/nested/child" "$c/dot-parent"
      install_operand="$c/dot-parent/../../installation with spaces"
      ;;
  esac
  printf 'var_addon_install_path=%q\n' "$install_operand" > "$c/context.sh"
  : > "$c/stdin"
  : > "$c/order"
  : > "$c/events"
  touch "$c/build.log" "$c/errors.log" "$c/retry.log" "$c/retry-errors.log"
  cat > "$c/installation with spaces/runtipi-cli" << 'CLI'
#!/bin/bash
exec python3 "$CASE_ROOT/model.py" cli "$@"
CLI
  chmod +x "$c/installation with spaces/runtipi-cli"
  cat > "$c/bin/docker" << 'DOCKER'
#!/bin/bash
exec python3 "$CASE_ROOT/model.py" "$@"
DOCKER
  chmod +x "$c/bin/docker"
  cat > "$c/model.py" << 'MODEL'
import json
import os
from pathlib import Path
import sys

c = Path(os.environ["CASE_ROOT"])
root = c / "installation with spaces"
fault = os.environ["FAULT"]
args = sys.argv[1:]
project = "chosen_project"
owned, foreign = "a" * 64, "b" * 64
network, external_network, foreign_network = "c" * 64, "d" * 64, "e" * 64
state_path = c / "engine.json"


def seed():
    def container(identity, name, owner, working_dir, source):
        return dict(id=identity, name="/" + name, status="running", running=True,
                    project=owner, service="backend", working_dir=str(working_dir),
                    config_files=str(working_dir / "docker-compose.yml"),
                    mounts=[dict(type="bind", source=str(source))])
    result = dict(
        containers={owned: container(owned, "runtipi", project, root, root / "data"),
                    foreign: container(foreign, "unrelated", "other", c / "outside", c / "outside")},
        networks={network: dict(id=network, name="chosen_core", project=project, logical="core"),
                  external_network: dict(id=external_network, name="shared-net", project="other", logical="shared"),
                  foreign_network: dict(id=foreign_network, name="unrelated-net", project="other", logical="other")},
        volumes={"chosen_project_data": dict(name="chosen_project_data", project=project, logical="data"),
                 "shared-volume": dict(name="shared-volume", project="other", logical="shared")},
        info=0, config=0, phase="before")
    if fault == "orphan-network":
        result["networks"]["f" * 64] = dict(id="f" * 64, name="old_core", project=project, logical="old")
    return result


def save():
    state_path.write_text(json.dumps(state, sort_keys=True))


def output(value):
    print(json.dumps(value))


def fail(status):
    print("native failure " + str(status), file=sys.stderr)
    save()
    raise SystemExit(status)


def require(condition):
    if not condition:
        print("unexpected native argv/cwd", file=sys.stderr)
        raise SystemExit(91)


def event(name):
    with (c / "order").open("a") as stream:
        stream.write(name + "\n")


def remove_core(keep_network=False):
    state["containers"].pop(owned, None)
    if not keep_network:
        state["networks"].pop(network, None)
        state["networks"].pop("f" * 64, None)


def compose_config(cli):
    if fault == "config":
        fail(46)
    if not cli:
        state["config"] += 1
    selected = os.environ.get("COMPOSE_PROJECT_NAME", project)
    require(selected == project)
    if fault == "project-before" and state["config"] >= 2:
        selected = "changed_project"
    if fault == "project-final" and state["phase"] == "down":
        selected = "changed_project"
    if cli and fault == "cli-project":
        selected = "other_project"
    value = dict(name=selected, services={"backend": dict(container_name="runtipi",
                 environment={"SECRET": "PRIVATE_CONFIG_SENTINEL"})},
                 networks={"core": dict(name="chosen_core", external=False),
                           "shared": dict(name="shared-net", external=True)},
                 volumes={"data": dict(name="chosen_project_data", external=False),
                          "shared": dict(name="shared-volume", external=True)})
    if cli and fault == "network-conflict":
        value["networks"]["shared"]["external"] = False
    if fault == "malformed-config":
        value["services"] = []
    if fault == "malformed-networks":
        value["networks"] = False
    if fault == "malformed-external":
        value["networks"]["shared"]["external"] = "true"
    if fault == "config-final-error" and state["phase"] == "down":
        fail(46)
    output(value)


def list_resources(kind):
    if fault == "list" or fault == "list-cli" and state["phase"] == "cli" or fault == "list-down" and state["phase"] == "down":
        fail(47)
    if fault == "malformed-list":
        print("not-a-full-id")
        return
    prefixes = {
        "container": [["container", "ls", "--all", "--quiet", "--no-trunc"],
                      ["container", "ls", "--quiet", "--no-trunc"]],
        "network": [["network", "ls", "--quiet", "--no-trunc"]],
        "volume": [["volume", "ls", "--quiet"]],
    }
    prefix = next((p for p in prefixes[kind] if args[:len(p)] == p), None)
    require(prefix is not None)
    tail = args[len(prefix):]
    require(not tail or len(tail) == 2 and tail[0] == "--filter")
    selector = tail[1] if tail else None
    if selector and selector.startswith("label="):
        require(selector == "label=com.docker.compose.project=" + project)
    if selector and selector.startswith("id="):
        require(selector[3:] in (owned, foreign, network, external_network, foreign_network, "f" * 64))
    if selector and selector.startswith("name="):
        require(selector[5:] in ("^/runtipi$", "^/runtipi-reverse-proxy$", "^/runtipi-db$", "^/runtipi-queue$",
                               "chosen_core", "shared-net", "chosen_project_data", "shared-volume"))
    for identity, record in state[kind + "s"].items():
        if kind == "container" and "--all" not in prefix and not record["running"]:
            continue
        if selector:
            key, value = selector.split("=", 1)
            if key == "label" and record["project"] != value.split("=", 1)[1]:
                continue
            if key == "id" and identity != value:
                continue
            if key == "name":
                # Deliberately return a false-positive name-filter result as well.
                match = record["name"] == value.removeprefix("^").removesuffix("$")
                if not match and not (kind == "container" and identity == foreign):
                    continue
        print(identity)
    if state["phase"] != "before":
        event("observe-" + state["phase"] + "-" + kind)


def inspect_resource(kind):
    if fault == "inspect" or fault == "inspect-down" and state["phase"] == "down":
        fail(48)
    require(len(args) == 5 and args[2] == "--format")
    templates = {
        "container": '{"id":{{json .Id}},"name":{{json .Name}},"status":{{json .State.Status}},"running":{{json .State.Running}},"project":{{json (index .Config.Labels "com.docker.compose.project")}},"service":{{json (index .Config.Labels "com.docker.compose.service")}},"working_dir":{{json (index .Config.Labels "com.docker.compose.project.working_dir")}},"config_files":{{json (index .Config.Labels "com.docker.compose.project.config_files")}},"mounts":[{{range $i, $m := .Mounts}}{{if $i}},{{end}}{"type":{{json $m.Type}},"source":{{json $m.Source}}}{{end}}]}',
        "network": '{"id":{{json .Id}},"name":{{json .Name}},"project":{{json (index .Labels "com.docker.compose.project")}},"logical":{{json (index .Labels "com.docker.compose.network")}}}',
        "volume": '{"name":{{json .Name}},"project":{{json (index .Labels "com.docker.compose.project")}},"logical":{{json (index .Labels "com.docker.compose.volume")}}}',
    }
    require(args[3] == templates[kind])
    identity = args[4]
    require(identity in state[kind + "s"])
    value = dict(state[kind + "s"][identity])
    if kind == "container" and identity == owned:
        if fault == "missing-provenance":
            value["working_dir"] = None
        if fault == "foreign-provenance":
            value["working_dir"] = str(c / "outside")
    if kind == "container" and identity == foreign:
        if fault == "unlabelled-foreign":
            for key in ("project", "service", "working_dir", "config_files"):
                value[key] = ""
        if fault == "foreign-fixed":
            value["name"] = "/runtipi-db"
        if fault in ("bind-root", "bind-ancestor", "bind-descendant", "bind-unreadable") or fault == "bind-final" and state["phase"] == "down":
            path = {"bind-root": root, "bind-ancestor": c, "bind-descendant": root / "data",
                    "bind-unreadable": c / "missing-bind"}.get(fault, root)
            value["mounts"] = [dict(type="bind", source=str(path))]
    if fault == "malformed-inspect":
        value = []
    output(value)


def main():
    require(Path.cwd() == root)
    with (c / "events").open("a") as stream:
        stream.write(json.dumps(args) + "\n")
    if args == ["info", "--format", "{{.ID}}"]:
        state["info"] += 1
        if fault == "daemon" or fault == "daemon-final-error" and state["phase"] == "down":
            fail(41)
        if fault == "malformed-daemon":
            print("two\ndaemons")
            return
        changed = fault == "daemon-before" and state["info"] >= 2 or fault == "daemon-final" and state["phase"] == "down"
        print("changed-daemon" if changed else "owned-daemon")
    elif args == ["compose", "version"]:
        if fault == "compose":
            fail(42)
        print("Docker Compose model")
    elif args in (["compose", "config", "--format", "json"],
                  ["compose", "-f", str(root / "docker-compose.yml"), "config", "--format", "json"]):
        compose_config(args[1] == "-f")
    elif args == ["cli", "stop"]:
        event("cli-stop")
        print("native-cli-stdout")
        print("native-cli-stderr", file=sys.stderr)
        if fault == "cli":
            fail(43)
        state["phase"] = "cli"
        if fault == "cli-zero-backend":
            pass
        elif fault == "renamed-container":
            state["containers"][owned]["name"] = "/renamed"
            state["containers"][owned]["project"] = "other"
            state["networks"].pop(network, None)
        else:
            remove_core(keep_network=fault == "cli-partial")
    elif args == ["compose", "down", "--remove-orphans"]:
        event("compose-down")
        print("native-down-stdout")
        print("native-down-stderr", file=sys.stderr)
        if fault == "down":
            fail(44)
        remove_core(keep_network=fault == "down-network")
        state["phase"] = "down"
        if fault == "lost-volume":
            state["volumes"].pop("chosen_project_data", None)
        if fault == "lost-external-network":
            state["networks"].pop(external_network, None)
    elif args == ["compose", "ps", "--all", "--quiet"]:
        event("compose-ps")
        if fault == "ps":
            fail(45)
        if fault == "remaining":
            print(owned)
        else:
            for identity, record in state["containers"].items():
                if record["project"] == project:
                    print(identity)
    elif len(args) >= 2 and args[0] in ("container", "network", "volume") and args[1] == "ls":
        list_resources(args[0])
    elif len(args) >= 2 and args[0] in ("container", "network", "volume") and args[1] == "inspect":
        inspect_resource(args[0])
    else:
        require(False)


state = json.loads(state_path.read_text()) if state_path.exists() else seed()
main()
save()
MODEL
  case "$fault" in
    no-cli | down | down-network | remaining) rm -- "$c/installation with spaces/runtipi-cli" ;;
    non-executable) chmod -x "$c/installation with spaces/runtipi-cli" ;;
    broken-cli)
      mv -- "$c/installation with spaces/runtipi-cli" "$c/saved-cli"
      ln -s missing-cli "$c/installation with spaces/runtipi-cli"
      ;;
    cli-symlink-root)
      mv -- "$c/installation with spaces/runtipi-cli" "$c/outside/runtipi-cli"
      ln -s "$c/outside/runtipi-cli" "$c/installation with spaces/runtipi-cli"
      ;;
    missing-installation) mv -- "$c/installation with spaces" "$c/saved-installation" ;;
  esac
}

runtime_hooks_runtipi_removal_assert() {
  printf '%s\0' -rf -- "$install_operand" > "$c/removal.expected"
  check "$(cmp -s "$c/removal.argv" "$c/removal.expected" && printf identical || printf different)" identical "$variant preserves original removal argv"
}

runtime_hooks_runtipi_assert() {
  runtime_hooks_uninstall_assert
  check "$(cat "$c/outside/sentinel")" 'outside state' "$variant retains outside/mounted bytes"
  check "$(stat -c '%d:%i:%a:%u:%g:%Y' "$c/outside" "$c/outside/sentinel")" "$outside_metadata_before" "$variant retains outside/mounted metadata"
  check "$(cat "$c/volumes/chosen_project_data")" 'owned named volume bytes' "$variant retains named volume bytes"
  check "$(cat "$c/volumes/shared-volume")" 'external volume bytes' "$variant retains external volume bytes"
  check "$(find "$c" -maxdepth 1 -name 'runtipi-uninstall.*' | wc -l)" 0 "$variant cleans its private observation stage"
  check "$(grep -l PRIVATE_CONFIG_SENTINEL "$c/output" "$c/build.log" "$c/errors.log" 2> /dev/null | wc -l)" 0 "$variant never logs full config"
  local token destination="$c/output" other="$c/build.log"
  if [[ "$mode" == no ]]; then destination="$c/build.log" other="$c/output"; fi
  for token in cli down; do
    local event=cli-stop
    [[ "$token" != down ]] || event=compose-down
    if grep -Fxq "$event" "$c/order"; then
      check "$(grep -Fxc "native-$token-stdout" "$destination" || true)" 1 "$variant $token stdout follows STD"
      check "$(grep -Fxc "native-$token-stderr" "$destination" || true)" 1 "$variant $token stderr preserved by STD"
      if [[ "$rc" == 0 ]]; then
        check "$(grep -Fc "native-$token-" "$other" 2> /dev/null || true)" 0 "$variant $token output not duplicated"
      fi
    fi
  done
  if [[ "$rc" != 0 ]]; then
    check "$(runtime_hooks_command_digest)" "$(cat "$c/commands.before")" "$variant preserves frozen commands, aliases and marker bytes"
    check "$(grep -c 'has been uninstalled\|uninstall complete' "$c/output" || true)" 0 "$variant no false uninstall success"
    check "$(grep -c '^remove-installation$' "$c/order" || true)" "$([[ "$fault" == remove ]] && printf 1 || printf 0)" "$variant stops before installation removal"
    local installation="$c/installation with spaces"
    [[ "$fault" != missing-installation ]] || installation="$c/saved-installation"
    check "$(cat "$installation/data/sentinel")" 'persistent data' "$variant preserves application data"
    check "$(cat "$installation/.env")" 'PRIVATE_CONFIG_SENTINEL=never-log-me' "$variant preserves configuration"
    check "$(sha256sum "$installation/docker-compose.yml" | cut -d' ' -f1)" "$compose_before" "$variant preserves Compose bytes"
    check "$(runtime_hooks_installation_digest "$installation")" "$installation_before" "$variant retains all installation bytes, links and modes"
  else
    check "$(test -e "$c/installation with spaces" && printf present || printf absent)" absent "$variant removes selected installation"
    runtime_hooks_runtipi_removal_assert
  fi
  python3 - "$c" "$fault" "$rc" << 'ASSERT'
import json
from pathlib import Path
import sys
c, fault, rc = Path(sys.argv[1]), sys.argv[2], int(sys.argv[3])
events = (c / "order").read_text().splitlines()
state = json.loads((c / "engine.json").read_text()) if (c / "engine.json").exists() else None
if state is not None:
    assert state["containers"]["b" * 64]["name"] == "/unrelated"
    assert state["networks"]["e" * 64]["name"] == "unrelated-net"
    assert state["volumes"]["shared-volume"]["project"] == "other"
if "compose-down" in events and "cli-stop" in events:
    assert events.index("cli-stop") < events.index("observe-cli-container") < events.index("compose-down")
    assert events.index("observe-cli-network") < events.index("compose-down")
if "remove-installation" in events:
    assert events.index("compose-down") < events.index("observe-down-container") < events.index("compose-ps") < events.index("remove-installation")
    assert events.index("observe-down-network") < events.index("remove-installation")
if fault in ("cli", "cli-zero-backend", "cli-partial", "renamed-container") and rc:
    assert "compose-down" not in events
    assert "ok Stopped Runtipi" not in (c / "output").read_text()
if rc == 0:
    assert "a" * 64 not in state["containers"]
    assert "c" * 64 not in state["networks"]
    assert "f" * 64 not in state["networks"]
    assert state["networks"]["d" * 64]["name"] == "shared-net"
    assert state["volumes"]["chosen_project_data"]["project"] == "chosen_project"
ASSERT
}

runtime_hooks_more_cases() {
  local compose_before installation_before installation case_fault install_operand outside_metadata_before
  for mode in no yes; do
    for case_fault in none no-cli project-env matching-root unlabelled-foreign orphan-network missing-docker missing-jq missing-realpath daemon compose cli down ps remaining non-executable broken-cli missing-installation mount mount-alias mount-dot mount-dot-dot remove config list inspect list-cli list-down inspect-down config-final-error daemon-final-error malformed-config malformed-networks malformed-external malformed-daemon malformed-list malformed-inspect cli-root cli-symlink-root cli-project network-conflict foreign-fixed daemon-before daemon-final project-before project-final missing-provenance foreign-provenance cli-zero-backend cli-partial down-network renamed-container bind-root bind-ancestor bind-descendant bind-unreadable bind-final lost-volume lost-external-network; do
      fault=$case_fault variant=$case_fault role=uninstall
      c="$work/$mode-$case_fault"
      runtime_hooks_runtipi_setup
      installation="$c/installation with spaces"
      [[ "$fault" != missing-installation ]] || installation="$c/saved-installation"
      compose_before=$(sha256sum "$installation/docker-compose.yml" | cut -d' ' -f1)
      installation_before=$(runtime_hooks_installation_digest "$installation")
      outside_metadata_before=$(stat -c '%d:%i:%a:%u:%g:%Y' "$c/outside" "$c/outside/sentinel")
      runtime_hooks_prepare
      rc=0
      runtime_hooks_invoke uninstall "$fault" "$c/output" "$c/build.log" "$c/errors.log" || rc=$?
      expected=69
      case "$fault" in
        none | no-cli | project-env | matching-root | unlabelled-foreign | orphan-network) expected=0 ;;
        missing-docker | missing-jq | missing-realpath) expected=127 ;;
        daemon | daemon-final-error) expected=41 ;; compose) expected=42 ;; cli) expected=43 ;; down) expected=44 ;; ps) expected=45 ;;
        config | config-final-error) expected=46 ;; list | list-cli | list-down) expected=47 ;; inspect | inspect-down) expected=48 ;; remove) expected=49 ;;
        mount | mount-alias | mount-dot | mount-dot-dot) expected=252 ;; bind-unreadable) expected=1 ;;
      esac
      check "$rc" "$expected" "runtipi/$mode/$fault exact cold status"
      runtime_hooks_runtipi_assert
      if [[ "$expected" != 0 ]]; then
        # Withdraw only the injected fault. Partial native effects are not repaired.
        case "$fault" in
          missing-installation) mv -- "$c/saved-installation" "$c/installation with spaces" ;;
          non-executable) chmod +x "$c/installation with spaces/runtipi-cli" ;;
          broken-cli)
            rm -- "$c/installation with spaces/runtipi-cli"
            mv -- "$c/saved-cli" "$c/installation with spaces/runtipi-cli"
            ;;
          cli-symlink-root)
            rm -- "$c/installation with spaces/runtipi-cli"
            mv -- "$c/outside/runtipi-cli" "$c/installation with spaces/runtipi-cli"
            ;;
          renamed-container | lost-volume | lost-external-network) continue ;;
        esac
        fault=none
        rc=0
        runtime_hooks_invoke uninstall none "$c/retry-output" "$c/retry.log" "$c/retry-errors.log" || rc=$?
        check "$rc" 0 "runtipi/$mode/$case_fault fresh-process retained-command retry"
        runtime_hooks_uninstall_assert
        check "$(test -e "$c/installation with spaces" && printf present || printf absent)" absent "$case_fault retry removes selected installation"
        check "$(cat "$c/outside/sentinel")" 'outside state' "$case_fault retry preserves outside bytes"
        case "$case_fault" in
          mount | mount-alias | mount-dot | mount-dot-dot)
            check "$(stat -c '%d:%i:%a:%u:%g:%Y' "$c/outside" "$c/outside/sentinel")" "$outside_metadata_before" "$case_fault retry preserves mount metadata"
            ;;
        esac
        runtime_hooks_runtipi_removal_assert
      fi
    done
  done
}

runtime_hooks_main "$@"
