#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 community-scripts ORG
# Author: MickLesk (CanbiZ)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://github.com/tubearchivist/tubearchivist

# shellcheck disable=SC2034 # Read by the framework.
APP="Tube Archivist"
var_tags="${var_tags:-media;youtube;archiving}"
var_cpu="${var_cpu:-4}"
var_ram="${var_ram:-6144}"
var_disk="${var_disk:-30}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

# One definition-only body, encoded with the framework's normal var_lxc_ context.
# The installed file is the shared recipe; the frozen copy can repair an
# interrupted first publication without fetching current framework source.
var_lxc_ta_recipe=$(
  cat << 'TA_RECIPE'
#!/usr/bin/env bash
# shellcheck disable=SC2154 # Framework and recipe-scoped context.

ta_refuse() {
  msg_error "$1"
  return 65
}

ta_publish_recipe() (
  local path=/usr/local/lib/tubearchivist-deploy.sh stage
  install -d /usr/local/lib || return "$?"
  if [[ -f "$path" && ! -L "$path" ]] && cmp -s -- "$path" <<< "$var_lxc_ta_recipe"; then return 0; fi
  stage=$(mktemp "${path}.XXXXXXXX") || return "$?"
  trap 'rm -f -- "$stage"' EXIT
  printf '%s\n' "$var_lxc_ta_recipe" > "$stage" || return "$?"
  bash -n "$stage" || return "$?"
  bash -c 'source "$1" && declare -F ta_recipe_main >/dev/null' bash "$stage" || return "$?"
  chmod 0644 "$stage" || return "$?"
  mv -Tf -- "$stage" "$path"
)

ta_systemd_env() {
  local file=$1
  shift
  systemd-run --quiet --wait --pipe --collect -p "EnvironmentFile=$file" \
    -p "WorkingDirectory=$ta_backend" \
    --setenv="PATH=$ta_root/.venv/bin:/usr/local/bin:/usr/bin:/bin" \
    --setenv="TMPDIR=${TMPDIR:-/var/tmp}" -- "$@"
}

ta_read_settings() {
  # Return only public settings and filesystem names. All other environment
  # variables, including credentials, are consumed only inside this unit.
  ta_systemd_env "$ta_env" /usr/bin/python3 -I -c '
import json, os, re, sys
from pathlib import Path

backend = Path(sys.argv[1])
env = os.environ

def port(key):
    if key not in env:
        return ""
    value = env[key]
    if not re.fullmatch(r"[0-9]{1,5}", value) or not 1 <= int(value) <= 65535:
        sys.exit("Tube Archivist: " + key + " must be a TCP port from 1 to 65535")
    return str(int(value))

if not env.get("TA_HOST") or Path(env.get("TA_APP_DIR", "/app")) != backend:
    sys.exit("Tube Archivist: configure TA_HOST and TA_APP_DIR for the native backend before retrying")
paths = {key: env[key] for key in (
    "TA_CACHE_DIR", "TA_MEDIA_DIR", "ES_SNAPSHOT_DIR", "TA_PASSWORD_FILE", "ELASTIC_PASSWORD_FILE"
) if key in env}
print(json.dumps({"port": port("TA_PORT"), "private": port("TA_BACKEND_PORT"), "paths": paths}))
' "$ta_backend"
}

ta_context() {
  local settings status=0
  if (($#)); then settings=$1; else settings=$(ta_read_settings) || return "$?"; fi
  # Inventory in the updater/replacement owner's mount namespace, not the
  # systemd manager's. The EnvironmentFile reader returns only public inputs.
  /usr/bin/python3 -I - "$ta_root" "$ta_backend" "$settings" "${CLEAN_INSTALL_KEEP_PATHS[@]}" << 'PY' || status=$?
import json, os, re, sys
from pathlib import Path

root, backend = map(Path, sys.argv[1:3])
settings = json.loads(sys.argv[3])
env = settings["paths"] if settings is not None else {}
keep = set()
venv = root / ".venv"
runtime = (venv, root / "frontend", *(backend / entry for entry in (
    "static", "staticfiles", "run.sh", "backend_start.py", "config", "manage.py", "requirements.txt"
)))

def refuse(message):
    print("Tube Archivist: " + message, file=sys.stderr)
    sys.exit(65)

def overlaps(left, right):
    return left.is_relative_to(right) or right.is_relative_to(left)

def decode(field):
    return Path(re.sub(r"\\([0-7]{3})", lambda m: chr(int(m[1], 8)), field))

mounts = {}
for line in Path("/proc/self/mountinfo").read_text(errors="surrogateescape").split("\n"):
    if line:
        mid, _, device, fs_root, target, *_ = line.split(" ")
        mounts[mid] = device, decode(fs_root), decode(target)

def mounted_identity(path):
    # O_PATH opens no file contents. fdinfo identifies the actual covering
    # mount even when two mounts stack at the same pathname on one device.
    fd = os.open(path, os.O_PATH)
    try:
        info = Path(f"/proc/self/fdinfo/{fd}").read_text()
        mid = re.search(r"(?m)^mnt_id:\s*(\d+)$", info)[1]
        stat = os.fstat(fd)
        return mid, (stat.st_dev, stat.st_ino)
    finally:
        os.close(fd)

def coordinates(path):
    mid, identity = mounted_identity(path)
    device, fs_root, target = mounts[mid]
    return device, fs_root / path.relative_to(target), identity

def keep_path(path):
    for entry in runtime:
        if overlaps(path, entry):
            refuse(f"persistent path {path} overlaps generated runtime path {entry}")
    if path == root:
        refuse("a data or environment path resolves to the whole source tree")
    if not path.is_relative_to(root):
        return
    name = path.relative_to(root).as_posix()
    if any(c in name for c in "\r\n*?[]"):
        refuse("a data or environment path cannot be protected by literal keeps")
    keep.add(name)

def backing(path):
    device, coordinate, identity = coordinates(path)
    for other_device, fs_root, target in mounts.values():
        if device != other_device or not coordinate.is_relative_to(fs_root):
            continue
        candidate = target / coordinate.relative_to(fs_root)
        if candidate == path or not overlaps(candidate, root):
            continue
        try:
            actual = mounted_identity(candidate)[1]
        except FileNotFoundError:
            continue  # An overmount can hide this projected name.
        if actual == identity:
            keep_path(candidate)
            keep_path(candidate.resolve(strict=True))

def protect(label, path, directory=False, optional=False):
    absent = optional and not path.exists() and not path.is_symlink()
    if not absent and not (path.is_dir() if directory else path.is_file()):
        refuse(label + " does not name an existing " + ("directory" if directory else "regular file"))
    # Protect both lexical and final paths and any in-tree symlink in the
    # traversal, even through aliases that start or finish outside the tree.
    current = Path("/")
    remaining = list(path.parts[1:])
    links = 0
    while remaining:
        part = remaining.pop(0)
        if part == "..":
            current = current.parent
            continue
        candidate = current / part
        if candidate.is_symlink():
            keep_path(candidate)
            links += 1
            if links > 40:
                refuse(label + " has an invalid symlink chain")
            target = candidate.readlink()
            if target.is_absolute():
                current = Path("/")
            remaining[:0] = list(target.parts[1:] if target.is_absolute() else target.parts)
        else:
            current = candidate
    if not absent:
        keep_path(current)
        keep_path(Path(os.path.normpath(path)))
        backing(current)
        if directory:
            # A real bind nested inside protected storage also retains its
            # backing name, even though it is not itself an EnvironmentFile value.
            for mid, (_, _, target) in mounts.items():
                if target != current and target.is_relative_to(current) and mounted_identity(target)[0] == mid:
                    backing(target)
        return current

if venv.is_symlink() or (venv.exists() and not venv.is_dir()):
    refuse("the managed .venv is not a plain directory; move it before retrying")
if any(target.is_relative_to(venv) for _, _, target in mounts.values()):
    refuse("the managed .venv contains a mount; move it before retrying")
for mid, (_, _, target) in mounts.items():
    if target != root and target.is_relative_to(root) and mounted_identity(target)[0] == mid:
        keep_path(target)
        backing(target)
# An external mount can also use an unconfigured part of .venv as backing.
# Only filesystem-coordinate matches, verified by inode, can establish this.
if venv.exists():
    venv_device, venv_coordinate, _ = coordinates(venv)
    for mid, (device, fs_root, target) in mounts.items():
        if device == venv_device and fs_root.is_relative_to(venv_coordinate) and mounted_identity(target)[0] == mid:
            backing(target)

if settings is None:
    sys.exit(0)
for entry in sys.argv[4:]:
    keep_path(root / entry)
for name in ("cache", "media"):
    protect(name, root / name, True, optional=True)
protect("EnvironmentFile", root / ".env")
protect("backend/.env", backend / ".env", optional=True)
for key, default in (("TA_CACHE_DIR", "/cache"), ("TA_MEDIA_DIR", "/youtube")):
    value = env.get(key, default)
    if not value:
        refuse(key + " cannot be empty")
    path = Path(value)
    if path.is_absolute():
        protect(key, path, True)
    else:
        # Django resolves SQLite relative to its cwd; the app web helper
        # prefixes relative cache/media roots with /.
        protect(key, backend / path, True, optional=key == "TA_MEDIA_DIR")
        protect(key, Path("/") / path, True)
    if key == "TA_CACHE_DIR":
        db = backend / path / "db.sqlite3"
        real_db = protect("SQLite database", db, optional=True)
        # SQLite resolves the database symlink and uses sibling journals.
        # Protect sidecars named at either path, including sidecar aliases.
        for base in {db, real_db} - {None}:
            for suffix in ("-wal", "-shm", "-journal"):
                protect("SQLite sidecar", base.with_name(base.name + suffix), optional=True)
for label in ("/cache", "/youtube"):
    protect(label, Path(label), True, optional=True)
if "ES_SNAPSHOT_DIR" in env:
    snapshot = Path(env["ES_SNAPSHOT_DIR"])
    if not snapshot.is_absolute():
        refuse("set an absolute ES_SNAPSHOT_DIR so its Elasticsearch repository can be protected")
    protect("ES_SNAPSHOT_DIR", snapshot, True, optional=True)
for key in ("TA_PASSWORD_FILE", "ELASTIC_PASSWORD_FILE"):
    if env.get(key):
        protect(key, backend / env[key])
print(json.dumps({"port": settings["port"], "private": settings["private"], "keep": sorted(keep)}))
PY
  return "$status"
}

ta_check_units() {
  local unit props path expected digest stock rc
  for unit in ta-bgutil "${ta_units[@]}"; do
    path="/etc/systemd/system/$unit.service"
    props=$(systemctl show "$unit" --property=LoadState,FragmentPath,DropInPaths) || return "$?"
    props=$'\n'"$props"$'\n'
    if [[ "$props" == *$'\nDropInPaths=\n'* ]]; then
      if [[ "$props" == *$'\nLoadState=not-found\n'* && "$props" == *$'\nFragmentPath=\n'* ]]; then
        if [[ ! -e "$path" && ! -L "$path" && ("$unit" == ta-bgutil || "$ta_mode" == install) ]]; then continue; fi
        # The first new unit may have been renamed but not daemon-reloaded.
        [[ "$unit" == ta-bgutil && -f "$path" && ! -L "$path" ]] || {
          ta_refuse "Cannot identify $unit.service; inspect its fragment and drop-ins before retrying."
          return "$?"
        }
      elif [[ "$props" != *$'\nLoadState=loaded\n'* || "$props" != *$'\n'"FragmentPath=$path"$'\n'* ]]; then
        ta_refuse "Cannot identify $unit.service; inspect its fragment and drop-ins before retrying."
        return "$?"
      elif [[ "$unit" == ta-bgutil ]]; then
        ta_provider_loaded=yes
      fi
      if [[ -f "$path" && ! -L "$path" ]]; then
        expected=$(ta_render_unit "$unit") || return "$?"
        if cmp -s -- "$path" <<< "$expected"; then continue; else rc=$?; fi
        [[ "$rc" == 1 ]] || return "$rc"
        # Exact stock installer bytes. Compare each fragment independently:
        # a retry can see a mix of these and the new generated fragments.
        case "$unit" in
          tubearchivist) stock=76ac2957b1f8b435d4dd5bf2665ff6a84d86a6f5f9c4260a97558980207afbf9 ;;
          tubearchivist-celery) stock=02b3cbd45864329ee49d980055f2588b2cc6efdb584f3b9c731141c8213a2f11 ;;
          tubearchivist-beat) stock=ef3487cc42f1d73258281f78fcebaa16862a17aaa3590ddc8b4a25cb15ac9123 ;;
          *) stock='' ;;
        esac
        digest=$(sha256sum < "$path") || return "$?"
        [[ "${digest%% *}" != "$stock" ]] || continue
      fi
    fi
    ta_refuse "Cannot replace operator-owned $unit.service; inspect its fragment and drop-ins before retrying."
    return "$?"
  done
}

ta_legacy_site() {
  # Stock legacy site fingerprint, with only its public and private port
  # numbers normalized. A separately managed or edited route is not ours.
  local alias=$1 site=/etc/nginx/sites-available/default selected digest
  [[ -L "$alias" && -f "$alias" && ! -L "$site" && "$alias" -ef "$site" ]] || return 1
  digest=$(sed -E 's/^    listen [0-9]+;/    listen PORT;/; s#localhost:[0-9]+#localhost:PORT#g' "$site" | sha256sum) || return "$?"
  [[ "${digest%% *}" == 4e7108ee76f6831fdfd90487b6dabf44db1af77b5a2ba71736e2c413a893afa3 ]] || return 1
  selected=$(sed -nE 's/^    listen ([0-9]{1,5});$/\1/p' "$site") || return "$?"
  [[ "$selected" =~ ^[0-9]{1,5}$ ]] && ((10#$selected > 0 && 10#$selected <= 65535)) || return 1
  printf '%s\n' "$((10#$selected))"
}

ta_env_fingerprint() {
  ta_systemd_env "$1" /usr/bin/python3 -I -c '
import hashlib, json, os, sys
env = dict(os.environ)
for key in ("INVOCATION_ID", "SYSTEMD_EXEC_PID", "JOURNAL_STREAM", "MEMORY_PRESSURE_WATCH", "MEMORY_PRESSURE_WRITE"):
    env.pop(key, None)
if sys.argv[1]:
    env.pop("TA_BACKEND_PORT", None)
    env.setdefault("TA_PORT", sys.argv[1])
print(hashlib.sha256(json.dumps(env, sort_keys=True).encode()).hexdigest())
' "$2"
}

ta_migrate_env() (
  # Keep the operator alias and target metadata; validate the effective native
  # parse of all other keys before replacing the resolved regular file.
  set +x
  local real stage before after original now mount_rc=0
  real=$(realpath -e -- "$ta_env") || return "$?"
  [[ "$(stat -c %h -- "$real")" == 1 ]] || {
    ta_refuse "EnvironmentFile has multiple hardlinks; migrate its port keys manually."
    return "$?"
  }
  findmnt -rn -M "$real" > /dev/null || mount_rc=$?
  [[ "$mount_rc" == 1 ]] || {
    ta_refuse "EnvironmentFile is mounted or its mount state is unknown; migrate its port keys manually."
    return "$?"
  }
  original=$(sha256sum -- "$real") || return "$?"
  stage=$(mktemp -d "$(dirname -- "$real")/.ta-env.XXXXXXXX") || return "$?"
  trap 'rm -f -- "$stage/env"; rmdir -- "$stage"' EXIT
  cp -a -- "$real" "$stage/env" || return "$?"
  /usr/bin/python3 -I - "$stage/env" "$ta_port" "$ta_has_port" << 'PY' || return "$?"
import re, sys
from pathlib import Path
p = Path(sys.argv[1])
data = p.read_bytes()
key = rb"(?m)^[ \t]*TA_BACKEND_PORT[ \t]*=[^\n]*(?:\n|$)"
data = re.sub(key, b"", data)
if sys.argv[3] != "yes":
    data += (b"" if not data or data.endswith(b"\n") else b"\n")
    data += ("TA_PORT=" + sys.argv[2] + "\n").encode()
p.write_bytes(data)
PY
  before=$(ta_env_fingerprint "$ta_env" "$ta_port") || return "$?"
  after=$(ta_env_fingerprint "$stage/env" '') || return "$?"
  [[ "$before" == "$after" ]] || {
    ta_refuse "EnvironmentFile is not safely editable; migrate only TA_BACKEND_PORT and TA_PORT manually."
    return "$?"
  }
  now=$(sha256sum -- "$real") || return "$?"
  [[ "$original" == "$now" && "$ta_env" -ef "$real" ]] || {
    ta_refuse "EnvironmentFile changed during migration; inspect it and retry."
    return "$?"
  }
  mv -Tf -- "$stage/env" "$real"
)

ta_check_nginx_port() {
  # The native dump enumerates loaded includes (including conf.d/stream),
  # not every file under sites-available. Ignore only the owned site section.
  local ignore=$1 dump rc
  dump=$(nginx -T 2> /dev/null) || {
    rc=$?
    msg_error 'Cannot inspect the active Nginx configuration with nginx -T.'
    return "$rc"
  }
  /usr/bin/python3 -I -c '
import fnmatch, glob, os, re, sys

port, ignore, retired = sys.argv[1:4]
dump = sys.stdin.read()
parts = re.split(r"(?m)^# configuration file ([^\n]+):\n", dump)
if len(parts) == 1 or (ignore and parts[1::2].count(ignore) != 1):
    sys.exit(65)
if retired in parts[1::2]:
    sys.exit(66)
prefix = os.path.dirname(parts[1])
optional = False

# Tokenize directive words, quoted values, comments and block separators.
# Since direct Uvicorn uses a wildcard socket, any independent listen on
# the port is a conflict. Treat a server without a local listen as a
# possible implicit port 80, including when its include context is unclear.
lex = re.compile(r"(?P<comment>\#[^\n]*)|(?P<sep>[{};])|(?P<word>(?:\"(?:\\.|[^\"\\])*\"|\x27(?:\\.|[^\x27\\])*\x27|\\.|\$\{[^}]*\}|[^\s{};\x27\"\\])+)", re.S)
for name, body in zip(parts[1::2], parts[2::2], strict=True):
    if name == ignore:
        continue
    words, blocks = [], []
    for match in lex.finditer(body):
        if match.lastgroup == "comment":
            continue
        if match.lastgroup == "word":
            words.append(re.sub(r"\\(.)", r"\1", match[0].strip("\"\x27")))
            continue
        if match[0] == "{":
            blocks.append(False if words == ["server"] else None)
        elif match[0] == "}" and blocks:
            if blocks.pop() is False and port == "80":
                sys.exit(65)
        elif match[0] == ";" and words[:1] == ["include"] and len(words) == 2 and ignore:
            pattern = os.path.join(prefix, words[1])
            # Nginx resolves relative includes against its main config prefix.
            # A fixed include is required; only globs can tolerate removal.
            # Refuse an alias spelling or a glob that would load the hidden
            # transition name as it would still serve the old route.
            matches = glob.glob(pattern) if glob.has_magic(pattern) else [pattern]
            for path in matches:
                if os.path.normpath(path) == ignore:
                    parent, basename = os.path.split(pattern)
                    if not glob.has_magic(basename) or glob.has_magic(parent):
                        sys.exit(66)
                    new_name = os.path.basename(retired)
                    if basename.startswith(".") and fnmatch.fnmatchcase(new_name, basename):
                        sys.exit(66)
                    optional = True
                elif os.path.exists(path) and os.path.samefile(path, ignore):
                    sys.exit(66)
            # A different include can match the transition name even if not
            # the active alias. Predict basename globs in the actual directory.
            parent, basename = os.path.split(pattern)
            if basename.startswith(".") and fnmatch.fnmatchcase(os.path.basename(retired), basename):
                if any(os.path.realpath(p) == os.path.dirname(retired) for p in glob.glob(parent)):
                    sys.exit(66)
        elif match[0] == ";" and words[:1] == ["listen"] and len(words) >= 2:
            if blocks and blocks[-1] is not None:
                blocks[-1] = True
            address = words[1]
            if not address.startswith("unix:"):
                explicit = re.search(r":([0-9]+)$", address)
                listener = int(explicit[1]) if explicit else int(address) if address.isdecimal() else 80
                if listener == int(port):
                    sys.exit(65)
        words.clear()
if ignore and not optional:
    sys.exit(66)
' "$ta_port" "$ignore" "$ta_retired" <<< "$dump" || {
    rc=$?
    if [[ "$rc" == 66 ]]; then
      ta_refuse 'Nginx requires the old site or would load the retiring alias; use an optional include glob that excludes the hidden alias.'
    else
      ta_refuse "Cannot prove Nginx will leave TCP port $ta_port available; inspect the independent listeners before retrying."
    fi
    return "$?"
  }
}

ta_nginx_admit() {
  local alias='' ignore='' rc
  if [[ -e "$ta_retired" || -L "$ta_retired" ]]; then
    [[ ! -e "$ta_site" && ! -L "$ta_site" ]] || {
      ta_refuse 'Both the active and retiring Nginx site names exist; inspect them before retrying.'
      return "$?"
    }
    alias=$ta_retired
  elif [[ -e "$ta_site" || -L "$ta_site" ]]; then
    alias=$ta_site
  fi
  if [[ -n "$alias" ]]; then
    if ta_legacy_port=$(ta_legacy_site "$alias"); then
      ta_port=${ta_port:-$ta_legacy_port}
      if [[ "$alias" == "$ta_site" ]]; then ignore=$alias; fi
    else
      rc=$?
      [[ "$rc" == 1 ]] || return "$rc"
      if [[ "$alias" == "$ta_retired" || -n "$private" || -z "$ta_port" ]]; then
        ta_refuse 'Cannot identify the app-owned legacy Nginx listener; migrate custom routing before updating.'
        return "$?"
      fi
    fi
  fi
  [[ -n "$ta_port" ]] || {
    ta_refuse 'No proven public port; set TA_PORT in the EnvironmentFile before retrying.'
    return "$?"
  }
  if [[ -n "$alias" ]] || command -v nginx > /dev/null; then
    ta_check_nginx_port "$ignore" || return "$?"
  fi
  if [[ -n "$ta_legacy_port" ]]; then ta_nginx_state > /dev/null || return "$?"; fi
}

ta_nginx_state() {
  local props
  props=$(systemctl show nginx --property=ActiveState,CanReload) || return "$?"
  case $'\n'"$props"$'\n' in
    *$'\nActiveState=active\n'*)
      if [[ $'\n'"$props"$'\n' == *$'\nCanReload=yes\n'* ]]; then
        printf 'active\n'
        return 0
      fi
      ;;
    *$'\nActiveState=inactive\n'* | *$'\nActiveState=failed\n'*)
      printf 'stopped\n'
      return 0
      ;;
  esac
  ta_refuse 'Cannot prove Nginx can reload its configuration; resolve its service state before retrying.'
}

ta_retire_site() {
  local selected state sockets attempt alias
  alias=$ta_retired
  if [[ -L "$ta_site" ]]; then alias=$ta_site; fi
  selected=$(ta_legacy_site "$alias") || return "$?"
  [[ "$selected" == "$ta_legacy_port" ]] || {
    ta_refuse 'Legacy Nginx site changed during deployment; inspect it before retrying.'
    return "$?"
  }
  state=$(ta_nginx_state) || return "$?"
  if [[ "$alias" == "$ta_site" ]]; then
    ta_check_nginx_port "$ta_site" || return "$?"
    # Atomic rename is both retirement and the durable obligation to reload.
    # A hidden sibling is outside Debian's sites-enabled/* glob and retains
    # the same target even when the original link uses a relative path.
    mv --no-copy -T --update=none-fail -- "$ta_site" "$ta_retired" || return "$?"
  fi
  ta_check_nginx_port '' || return "$?"
  if [[ "$state" == active ]]; then systemctl reload nginx || return "$?"; fi
  for ((attempt = 0; attempt < 20; attempt++)); do
    sockets=$(ss -H -ltn "sport = :$ta_port") || return "$?"
    [[ -n "$sockets" ]] || return 0
    sleep 0.5 || return "$?"
  done
  ta_refuse "TCP port $ta_port did not become free after retiring the Tube Archivist Nginx site."
}

ta_fresh_config() (
  # Never export or trace generated credentials. The only credential sink is
  # the private application EnvironmentFile inside the CT.
  set +x +a
  umask 077
  local password elastic stage address=${LOCAL_IP:-}
  [[ -n "$address" ]] || {
    ta_refuse 'No local address for TA_HOST.'
    return "$?"
  }
  if [[ "$address" == *:* ]]; then address="[$address]"; fi
  if [[ -e "$ta_env" || -L "$ta_env" ]]; then
    [[ -f "$ta_env" ]] || {
      ta_refuse 'Existing EnvironmentFile is not a regular file.'
      return "$?"
    }
    return 0
  fi
  password=$(generate_password 24) || return "$?"
  elastic=$(generate_password 24) || return "$?"
  stage=$(mktemp "$ta_root/.ta-env.XXXXXXXX") || return "$?"
  trap 'rm -f -- "$stage"' EXIT
  cat > "$stage" << EOF || return "$?"
TA_HOST=http://$address
TA_USERNAME=admin
TA_PASSWORD=$password
TA_PORT=80
TA_APP_DIR=$ta_backend
TA_CACHE_DIR=/cache
TA_MEDIA_DIR=/youtube
ES_SNAPSHOT_DIR=/var/lib/elasticsearch/snapshot
ELASTIC_PASSWORD=$elastic
REDIS_CON=redis://127.0.0.1:6379
ES_URL=http://127.0.0.1:9200
TZ=UTC
PYTHONUNBUFFERED=1
EOF
  ln -T -- "$stage" "$ta_env"
)

ta_fresh_data() {
  local name path target
  for name in cache media; do
    target="$ta_root/$name"
    path=/cache
    [[ "$name" != media ]] || path=/youtube
    if [[ ! -e "$path" && ! -L "$path" ]]; then
      if [[ ! -e "$target" && ! -L "$target" ]]; then mkdir -- "$target" || return "$?"; fi
      [[ -d "$target" ]] || {
        ta_refuse "$target is not a directory."
        return "$?"
      }
      ln -sT -- "$target" "$path" || return "$?"
    fi
    [[ -d "$path" ]] || {
      ta_refuse "$path is not a directory."
      return "$?"
    }
  done
}

ta_fresh_database() {
  setup_deb822_repo elastic-8.x https://artifacts.elastic.co/GPG-KEY-elasticsearch \
    https://artifacts.elastic.co/packages/8.x/apt stable main || return "$?"
  ES_JAVA_OPTS='-Xms1g -Xmx1g' $STD apt install -y elasticsearch || return "$?"
  cat > /etc/elasticsearch/elasticsearch.yml << 'EOF' || return "$?"
cluster.name: tubearchivist
path.data: /var/lib/elasticsearch
path.logs: /var/log/elasticsearch
path.repo: ["/var/lib/elasticsearch/snapshot"]
network.host: 127.0.0.1
xpack.security.enabled: false
xpack.security.transport.ssl.enabled: false
xpack.security.http.ssl.enabled: false
EOF
  install -d -o elasticsearch -g elasticsearch /var/lib/elasticsearch/snapshot || return "$?"
  printf '%s\n' -Xms1g -Xmx1g > /etc/elasticsearch/jvm.options.d/heap.options || return "$?"
  # Unprivileged LXC cannot change the VM-owned value itself.
  sysctl -w vm.max_map_count=262144 2> /dev/null || :
  systemctl enable -q elasticsearch redis-server
}

ta_build() {
  local release=$1 arch
  PYTHON_VERSION=3.14 setup_uv || return "$?"
  NODE_VERSION=24 setup_nodejs || return "$?"
  arch=$(uname -m) || return "$?"
  fetch_and_deploy_gh_release deno denoland/deno prebuild latest /usr/local/bin "deno-$arch-unknown-linux-gnu.zip" || return "$?"
  CLEAN_INSTALL=1 fetch_and_deploy_gh_release tubearchivist tubearchivist/tubearchivist tarball "$release" "$ta_root" || return "$?"
  [[ -f "$ta_backend/config/management/commands/ta_stop_on_error.py" ]] || {
    ta_refuse 'The selected Tube Archivist release does not have the native v0.6 startup contract.'
    return "$?"
  }
  # Source replacement preserves unmentioned top-level dotfiles. This recipe,
  # not the archive owner, owns replacing the old interpreter environment.
  ta_context "${ta_settings:-null}" > /dev/null || return "$?"
  $STD uv venv --clear --python 3.14 "$ta_root/.venv" || return "$?"
  # Upstream pins Celery but doesn't request its transport extra. The pinned
  # application requirements still select the version; the extra supplies the
  # dependencies Kombu needs to actually start with Redis.
  $STD uv pip install --python "$ta_root/.venv/bin/python" -r "$ta_backend/requirements.txt" 'celery[redis]' || return "$?"
  (
    cd "$ta_root/frontend" || return "$?"
    if [[ -f package-lock.json ]]; then $STD npm ci || return "$?"; else $STD npm install || return "$?"; fi
    $STD npm run build:deploy
  ) || return "$?"
  [[ -s "$ta_root/frontend/dist/index.html" ]] || {
    ta_refuse 'Frontend build produced no index.html.'
    return "$?"
  }
  mkdir -p -- "$ta_backend/static" || return "$?"
  cp -r -- "$ta_root/frontend/dist/." "$ta_backend/static/" || return "$?"
  cp -- "$ta_root/docker_assets/backend_start.py" "$ta_backend/backend_start.py" || return "$?"
  if [[ ! -e "$ta_backend/.env" && ! -L "$ta_backend/.env" ]]; then
    ln -sT -- "$ta_env" "$ta_backend/.env" || return "$?"
  fi
}

ta_build_provider() {
  # Match the plugin pinned by Tube Archivist 0.6, not yt-dlp nightly.
  CLEAN_INSTALL=1 fetch_and_deploy_gh_release ta-bgutil Brainicism/bgutil-ytdlp-pot-provider tarball 2.0.2 /opt/ta-bgutil || return "$?"
  (
    cd /opt/ta-bgutil/server || return "$?"
    $STD npm ci || return "$?"
    $STD ./node_modules/.bin/tsc || return "$?"
    [[ -s build/main.js ]]
  )
}

ta_render_unit() {
  local unit=$1 command after type=simple restart=on-failure
  if [[ "$unit" == ta-bgutil ]]; then
    cat << 'EOF'
[Unit]
Description=Tube Archivist BgUtil token provider
After=network.target

[Service]
WorkingDirectory=/opt/ta-bgutil/server
ExecStart=/usr/bin/node /opt/ta-bgutil/server/build/main.js --host 127.0.0.1 --port 4416
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
    return "$?"
  fi
  after="network.target elasticsearch.service redis-server.service ta-bgutil.service"
  case "$unit" in
    tubearchivist) command="$ta_backend/run.sh" ;;
    tubearchivist-celery)
      after="tubearchivist.service $after"
      command="$ta_root/.venv/bin/celery -A task.celery worker --loglevel=error --concurrency=4 --max-tasks-per-child=5 --max-memory-per-child=150000"
      ;;
    tubearchivist-beat)
      type=notify
      restart=always
      after="tubearchivist-celery.service $after"
      command="$ta_backend/run.sh beat"
      ;;
    *) return 65 ;;
  esac
  cat << EOF || return "$?"
[Unit]
Description=Tube Archivist ($unit)
After=$after

[Service]
Type=$type
User=root
WorkingDirectory=$ta_backend
EnvironmentFile=$ta_env
Environment=PATH=$ta_root/.venv/bin:/usr/local/bin:/usr/bin:/bin
ExecStart=$command
Restart=$restart
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  if [[ "$unit" == tubearchivist-beat ]]; then
    printf '\n[Service]\nNotifyAccess=main\nTimeoutStartSec=45\nRuntimeMaxSec=3600\n' || return "$?"
  fi
}

ta_write_units() (
  local stage unit
  stage=$(mktemp -d /etc/systemd/system/.tubearchivist.XXXXXXXX) || return "$?"
  trap 'rm -f -- "$stage"/*.service; rmdir -- "$stage"' EXIT
  for unit in ta-bgutil "${ta_units[@]}"; do
    ta_render_unit "$unit" > "$stage/$unit.service" || return "$?"
    chmod 0644 "$stage/$unit.service" || return "$?"
  done
  for unit in ta-bgutil "${ta_units[@]}"; do
    mv -Tf -- "$stage/$unit.service" "/etc/systemd/system/$unit.service" || return "$?"
  done
  systemctl daemon-reload
)

ta_write_launcher() {
  cat > "$ta_backend/run.sh" << 'TA_LAUNCHER' || return "$?"
#!/usr/bin/env bash
set -euo pipefail
if [[ ${1:-} == beat ]]; then
  # Ask Django for the real SQLite settings under this same EnvironmentFile.
  # query-only access does not create a replacement database during startup.
  ../.venv/bin/python manage.py shell -c 'from django.db import connection; c = connection.cursor(); c.execute("SELECT id FROM django_celery_beat_crontabschedule LIMIT 1")' > /dev/null
  # Celery emits beat_init after loading the real scheduler and before its
  # first tick. Do not instantiate a second scheduler or submit a probe task.
  exec ../.venv/bin/python -c '
import os, socket
from celery import signals
from celery.__main__ import main

@signals.beat_init.connect
def notify_ready(**kwargs):
    address = os.environ["NOTIFY_SOCKET"]
    if address.startswith("@"):
        address = "\0" + address[1:]
    with socket.socket(socket.AF_UNIX, socket.SOCK_DGRAM) as ready:
        ready.sendto(b"READY=1", address)

main()
' -A task beat --loglevel=error --scheduler django_celery_beat.schedulers:DatabaseScheduler
fi
exec ../.venv/bin/python backend_start.py
TA_LAUNCHER
  chmod 0755 "$ta_backend/run.sh"
}

ta_manage() {
  # Some upstream setup commands print environment diagnostics. Do not expose
  # their stdout or unredacted stderr, even in verbose installs.
  local rc
  if ta_systemd_env "$ta_env" "$ta_root/.venv/bin/python" manage.py "$@" > /dev/null 2>&1; then
    return 0
  else
    rc=$?
  fi
  msg_error "Tube Archivist manage.py $1 failed (status $rc). Check the native app configuration."
  return "$rc"
}

ta_configure_provider() {
  ta_manage shell -c '
from appsettings.src.config import AppConfig

current = AppConfig()
downloads = current.config["downloads"]
existing = downloads.get("pot_provider_url")
if not existing:
    local = "http://127.0.0.1:4416"
    current.update_config({"downloads": {"pot_provider_url": local}})
    if AppConfig().config["downloads"].get("pot_provider_url") != local:
        raise RuntimeError("Local token provider setting did not persist")
'
}

ta_wait_worker() {
  local response worker rc=1 attempt
  worker=$(hostname) || return "$?"
  worker="celery@$worker"
  # A new worker might not have subscribed at the first broadcast. Bound
  # each real reply as well as import/broker setup; do not enqueue a task.
  for ((attempt = 0; attempt < 6; attempt++)); do
    if response=$(ta_systemd_env "$ta_env" /usr/bin/timeout --kill-after=1 5 \
      "$ta_root/.venv/bin/celery" -A task.celery inspect --timeout=2 --destination "$worker" --json ping 2> /dev/null); then
      if jq -e --arg worker "$worker" '.[$worker].ok == "pong"' <<< "$response" > /dev/null; then return 0; else rc=$?; fi
    else
      rc=$?
    fi
  done
  msg_error "Tube Archivist Celery worker did not answer its readiness ping (status $rc)."
  return "$rc"
}

ta_provider_pid() {
  local properties
  properties=$(systemctl show ta-bgutil --property=ActiveState,MainPID) || return "$?"
  [[ $'\n'"$properties"$'\n' == *$'\nActiveState=active\n'* && "$properties" =~ (^|$'\n')MainPID=([1-9][0-9]*)($|$'\n') ]] || return 1
  printf '%s\n' "${BASH_REMATCH[2]}"
}

ta_provider_listener() {
  # Empty inventory is distinct from an unrecognized owner. The server's
  # main Node process must own every listener on this reserved port.
  local allow_empty=$1 sockets pid row owners
  sockets=$(ss -H -ltnp 'sport = :4416') || return "$?"
  if [[ -z "$sockets" ]]; then
    [[ "$allow_empty" == yes ]]
    return "$?"
  fi
  [[ "$ta_provider_loaded" == yes ]] || return 1
  pid=$(ta_provider_pid) || return "$?"
  while IFS= read -r row; do
    [[ "$row" =~ ^LISTEN[[:space:]]+[0-9]+[[:space:]]+[0-9]+[[:space:]]+127\.0\.0\.1:4416[[:space:]]+[^[:space:]]+[[:space:]]+users: ]] || return 1
    owners=$row
    [[ $owners =~ ,pid=([0-9]+),fd= ]] || return 1
    while [[ $owners =~ ,pid=([0-9]+),fd= ]]; do
      [[ ${BASH_REMATCH[1]} == "$pid" ]] || return 1
      owners=${owners#*"${BASH_REMATCH[0]}"}
    done
  done <<< "$sockets"
  printf '%s\n' "$pid"
}

ta_provider_admit() {
  local rc
  ta_provider_listener yes > /dev/null && return 0
  rc=$?
  [[ "$rc" == 1 ]] || return "$rc"
  ta_refuse 'TCP port 4416 is occupied without a proven ta-bgutil.service owner; move the independent listener before retrying.'
}

ta_wait_provider() {
  local before after response rc=1 attempt
  local ta_provider_loaded=yes
  for ((attempt = 0; attempt < 12; attempt++)); do
    if before=$(ta_provider_listener no) &&
      response=$(curl -fsS --max-time 3 http://127.0.0.1:4416/ping) &&
      jq -e '.version == "2.0.2"' <<< "$response" > /dev/null &&
      after=$(ta_provider_listener no) && [[ "$before" == "$after" ]]; then
      return 0
    else
      rc=$?
    fi
    sleep 1 || return "$?"
  done
  msg_error "No stable, healthy listener owned by ta-bgutil.service on 127.0.0.1:4416 (status $rc)."
  return "$rc"
}

ta_start() {
  local response
  systemctl start redis-server elasticsearch || return "$?"
  if [[ "$ta_mode" == install ]]; then
    curl -fsS --retry 40 --retry-connrefused --retry-delay 2 --retry-max-time 90 --max-time 4 \
      http://127.0.0.1:9200/_cluster/health > /dev/null || return "$?"
  fi
  systemctl enable -q ta-bgutil "${ta_units[@]}" || return "$?"
  systemctl start ta-bgutil || return "$?"
  ta_wait_provider || return "$?"
  ta_manage ta_stop_on_error || return "$?"
  ta_manage migrate --noinput || return "$?"
  ta_manage collectstatic --noinput --clear || return "$?"
  ta_manage ta_envcheck || return "$?"
  ta_manage ta_connection || return "$?"
  ta_manage ta_startup || return "$?"
  ta_configure_provider || return "$?"
  systemctl start tubearchivist || return "$?"
  response=$(curl -fsS --retry 35 --retry-connrefused --retry-delay 2 --retry-max-time 80 --max-time 4 \
    --header 'Host: localhost' "http://127.0.0.1:$ta_port/api/health/") || return "$?"
  jq -e '. == "OK"' <<< "$response" > /dev/null || return "$?"
  systemctl start tubearchivist-celery || return "$?"
  ta_wait_worker || return "$?"
  systemctl start tubearchivist-beat || return "$?"
  systemctl is-active --quiet tubearchivist-celery || return "$?"
  systemctl is-active --quiet tubearchivist-beat || return "$?"
}

ta_record_activation() (
  local version stage
  version=$(cat -- "$HOME/.tubearchivist") || return "$?"
  [[ -n "$version" ]] || return 65
  stage=$(mktemp "${ta_completed}.XXXXXXXX") || return "$?"
  trap 'rm -f -- "$stage"' EXIT
  printf '%s\n' "$version" > "$stage" || return "$?"
  mv -Tf -- "$stage" "$ta_completed"
)

ta_load_context() {
  local ctx keeps path
  ta_settings=$(ta_read_settings) || return "$?"
  ctx=$(ta_context "$ta_settings") || return "$?"
  private=$(jq -er .private <<< "$ctx") || return "$?"
  ta_port=$(jq -er .port <<< "$ctx") || return "$?"
  if [[ -n "$ta_port" ]]; then ta_has_port=yes; fi
  keeps=$(jq -er '.keep[]' <<< "$ctx") || return "$?"
  while IFS= read -r path; do CLEAN_INSTALL_KEEP_PATHS+=("$path"); done <<< "$keeps"
}

ta_prepare_deploy() {
  if [[ "$ta_cutover" == yes ]]; then
    ta_publish_source_updater || return "$?"
  fi
  ta_publish_recipe || return "$?"
  # shellcheck source=/dev/null
  source /usr/local/lib/tubearchivist-deploy.sh
}

ta_recipe_main() {
  local ta_mode=$1 ta_root=/opt/tubearchivist ta_site=/etc/nginx/sites-enabled/default
  local ta_backend="$ta_root/backend" ta_env="$ta_root/.env" release=latest
  local ta_port=80 ta_legacy_port='' ta_has_port=no ta_provider_loaded=no private='' rc ta_settings=null
  local ta_prepare=${2:-no} ta_cutover=${3:-no}
  local ta_completed="$HOME/.tubearchivist-native-v1" ta_retired="${ta_site%/*}/.tubearchivist-retiring"
  local UPDATE_FORCE=${UPDATE_FORCE:-0} FORCE_DEPLOY=${FORCE_DEPLOY:-0}
  local -a ta_units=(tubearchivist tubearchivist-celery tubearchivist-beat)
  # Capture inherited indexed-array entries before declaring the local extension.
  local -a previous=("${CLEAN_INSTALL_KEEP_PATHS[@]}")
  local -a CLEAN_INSTALL_KEEP_PATHS=("${previous[@]}" .env backend/.env cache media)

  if [[ "$ta_mode" == update ]]; then
    [[ -d "$ta_root" && ! -L "$ta_root" && -f "$ta_env" ]] || {
      ta_refuse 'No supported native Tube Archivist installation and EnvironmentFile found.'
      return "$?"
    }
    if [[ ! -f "$ta_completed" || -L "$ta_completed" || ! -f "$HOME/.tubearchivist" ]] ||
      ! cmp -s -- "$ta_completed" "$HOME/.tubearchivist"; then
      # The release helper records source publication, not native activation.
      # Force selection AND replacement even when a legacy marker is current.
      UPDATE_FORCE=1 FORCE_DEPLOY=1
    fi
    if check_for_gh_release tubearchivist tubearchivist/tubearchivist; then
      release=$CHECK_UPDATE_RELEASE
    else
      rc=$?
      [[ "$rc" == 1 ]] || return "$rc"
      if [[ "$ta_cutover" == yes ]]; then ta_prepare_deploy || return "$?"; fi
      return 0
    fi
    ta_check_units || return "$?"
    ta_load_context || return "$?"
    ta_nginx_admit || return "$?"
    ta_provider_admit || return "$?"
    if [[ "$ta_prepare" == yes ]]; then ta_prepare_deploy || return "$?"; fi
    # No source or service effects may precede configuration admission.
    rm -f -- "$ta_completed" || return "$?"
    if [[ -n "$private" || "$ta_has_port" != yes ]]; then ta_migrate_env || return "$?"; fi
    systemctl stop tubearchivist-beat tubearchivist-celery tubearchivist || return "$?"
    if [[ "$ta_provider_loaded" == yes ]]; then systemctl stop ta-bgutil || return "$?"; fi
  else
    ta_check_units || return "$?"
    ta_provider_admit || return "$?"
    # The template need not ship the system interpreter for semantic inventory.
    # Only this prerequisite can be installed before inventory admits the paths.
    if [[ ! -x /usr/bin/python3 ]]; then
      msg_info 'Installing system Python for Tube Archivist inventory'
      $STD apt install -y --no-install-recommends python3 || return "$?"
      msg_ok 'Installed system Python'
    fi
    ta_context null || return "$?"
    if [[ "$ta_prepare" == yes ]]; then ta_prepare_deploy || return "$?"; fi
  fi

  msg_info 'Preparing Tube Archivist runtime dependencies'
  # Keep system Python an explicit dependency so framework autoremove cannot
  # retire an initially auto-installed interpreter needed by later updates.
  $STD apt install -y build-essential git redis-server atomicparsley python3 libldap2-dev libsasl2-dev libssl-dev sqlite3 ffmpeg || return "$?"
  if [[ "$ta_mode" == install ]]; then
    mkdir -p -- "$ta_backend" || return "$?"
    ta_fresh_data || return "$?"
    ta_fresh_config || return "$?"
    ta_load_context || return "$?"
    [[ -n "$ta_port" && -z "$private" ]] || {
      ta_refuse 'Fresh native config requires TA_PORT without TA_BACKEND_PORT.'
      return "$?"
    }
    ta_fresh_database || return "$?"
  fi
  msg_ok 'Prepared Tube Archivist runtime dependencies'

  msg_info 'Building Tube Archivist and its local token provider'
  ta_build "$release" || return "$?"
  ta_build_provider || return "$?"
  ta_write_launcher || return "$?"
  ta_write_units || return "$?"
  msg_ok 'Built Tube Archivist and its local token provider'

  if [[ -n "$ta_legacy_port" ]]; then ta_retire_site || return "$?"; fi
  msg_info 'Initializing and checking Tube Archivist'
  ta_start || return "$?"
  if [[ -n "$ta_legacy_port" ]]; then rm -- "$ta_retired" || return "$?"; fi
  ta_record_activation || return "$?"
  msg_ok 'Tube Archivist is ready'
}
TA_RECIPE
)

# Only live app source defines this function. The bundle owner emits just the
# selected hook and var_lxc_* recipe, never the source-only entry point.
ta_publish_source_updater() {
  publish_lxc_update_bundle update_script --script-id tubearchivist -- \
    --requirements "$LXC_REQUIRED_CPU" "$LXC_REQUIRED_RAM" --
}

function install_script() {
  # shellcheck source=/dev/null
  source /dev/stdin <<< "$var_lxc_ta_recipe" || return "$?"
  ta_recipe_main install yes
}

function post_install_script() {
  printf '%s\n' "Tube Archivist: http://$IP" 'Initial login: admin; password in /opt/tubearchivist/.env inside the container.'
}

function update_script() {
  local cutover=no
  if declare -F ta_publish_source_updater > /dev/null; then
    if ! declare -F publish_lxc_update_bundle > /dev/null; then
      msg_error 'Tube Archivist source update requires the current LXC bundle publisher; use matching source and framework before retrying.'
      return 65
    fi
    cutover=yes
  fi
  check_container_storage || return "$?"
  # shellcheck source=/dev/null
  source /dev/stdin <<< "$var_lxc_ta_recipe" || return "$?"
  ta_recipe_main update yes "$cutover"
}

# shellcheck source=/dev/null
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id tubearchivist -- "$@"
