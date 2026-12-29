#!/usr/bin/env python3
"""Native consumers of the packaged Communico LXC, run only inside the CI VM.

No real user data, recovery keys or remote destinations are used. This checks
backup API/CLI availability, not a complete encrypted backup/restore.
"""
import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import time
from urllib.error import HTTPError, URLError
from urllib.parse import quote, urlsplit, urlunsplit
from urllib.request import Request, urlopen

PASSWORD = "Communico-install-test-1"
CONFIG = "/var/lib/communico/config/communico.toml"
UNIT = "/etc/systemd/system/communico.service"
TOPIC = "install-test-kept"
LEGACY_PORT = 8099
SAVED_PORT = 8098


def require(condition, description):
    if not condition:
        raise AssertionError(description)


def guest(ctid, *args, check=True):
    result = subprocess.run(
        ["pct", "exec", ctid, "--", *args],
        capture_output=True, text=True, timeout=600,
    )
    if check and result.returncode:
        # Never dump an application response or a journal containing setup codes.
        raise RuntimeError(f"guest command {args[0]} failed: status {result.returncode}")
    return result


def request(base, path, method="GET", body=None, token=None):
    headers = {"Origin": base}
    data = None
    if body is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(body).encode()
    if token:
        headers["Authorization"] = "Bearer " + token
    with urlopen(Request(base + path, data=data, headers=headers, method=method), timeout=30) as response:
        return json.load(response)


def wait_ready(base):
    deadline = time.monotonic() + 120
    while True:
        try:
            result = request(base, "/api/v1/setup/status")
            require(result.get("setupRequired") is False, "Home should already be configured")
            return
        except (URLError, TimeoutError, ConnectionError):
            if time.monotonic() >= deadline:
                raise RuntimeError("Admin listener did not become available") from None
            time.sleep(1)


def with_port(base, port):
    parsed = urlsplit(base)
    return urlunsplit((parsed.scheme, f"{parsed.hostname}:{port}", "", "", ""))


def login(base):
    return request(base, "/api/v1/session", "POST", {
        "username": "tester", "password": PASSWORD, "use": "bearer",
    })["token"]


def matrix_base(base):
    return with_port(base, 8008)


def matrix_login(base):
    result = request(matrix_base(base), "/_matrix/client/v3/login", "POST", {
        "type": "m.login.password",
        "identifier": {"type": "m.id.user", "user": "tester"},
        "password": PASSWORD,
    })
    return result["access_token"]


def binary_version(ctid):
    version = guest(ctid, "/usr/local/bin/communico", "--version").stdout.strip()
    require(re.fullmatch(r"communico \d+\.\d+\.\d+", version), "Executable reports a release version")
    return version


def require_current_release(ctid):
    release = request(
        "https://api.github.com", "/repos/thrudhame/communico/releases/latest",
        token=os.environ.get("GITHUB_TOKEN"),
    )
    require(binary_version(ctid) == "communico " + release["tag_name"].removeprefix("v"),
            "Installed executable matches the independently queried latest release")


def check_backups(base, ctid):
    token = login(base)
    discovery = request(base, "/api/v1/discovery")
    require("backups" in discovery["features"], "Packaged Admin advertises backups")
    status = request(base, "/api/v1/backups/status", token=token)
    require("anchor" in status, "Authenticated automated backup status is available")
    require(status["anchor"] is None, "Installer does not generate a recovery kit")
    usage = guest(
        ctid, "runuser", "-u", "communico", "--", "sh", "-c",
        "cd /var/lib/communico && "
        "COMMUNICO_CONFIG=/var/lib/communico/config/communico.toml "
        "TMPDIR=/var/cache/communico/tmp /usr/local/bin/communico backup-recover",
        check=False,
    )
    require(usage.returncode != 0 and "backup-recover inspect" in usage.stderr + usage.stdout,
            "Offline recovery command is packaged and prints its usage")


def create(base, state, ctid):
    state.mkdir(mode=0o700, parents=True)
    legacy = bool(os.environ.get("COMMUNICO_INITIAL_RELEASE"))
    if legacy:
        guest(ctid, "mkdir", "-p", "/etc/systemd/system/communico.service.d")
        guest(ctid, "sh", "-c",
              'printf "[Service]\\nEnvironment=COMMUNICO_ADMIN_HTTP_PORT=8099\\n" '
              "> /etc/systemd/system/communico.service.d/legacy-port.conf")
        guest(ctid, "systemctl", "daemon-reload")
        guest(ctid, "systemctl", "restart", "communico")
        # Setup stays on 80 even when the later Admin port is overridden.
        deadline = time.monotonic() + 120
        while True:
            try:
                status = request(base, "/api/v1/setup/status")
                require(status["adminPort"] == LEGACY_PORT, "Legacy override reaches setup")
                break
            except (URLError, TimeoutError, ConnectionError):
                require(time.monotonic() < deadline, "Legacy setup restarts")
                time.sleep(1)
        require(binary_version(ctid) == "communico 0.1.3", "Upgrade begins on real v0.1.3")
    else:
        status = request(base, "/api/v1/setup/status")
        require(status["listenPort"] == 80 and status["adminPort"] == 80, "Setup and proposed Admin use port80")
        require(status["adminBind"] == "0.0.0.0", "Setup suggests LAN-accessible Admin bind")
        # Recovery requires protected transport; LAN HTTP is not sufficient.
        try:
            request(base, "/api/v1/setup/restore/inspect", "POST", {})
        except HTTPError as error:
            require(error.code == 403 and json.load(error)["code"] == "trusted_transport_required",
                    "Restore refuses plain LAN HTTP")
        else:
            raise AssertionError("Restore accepted plain LAN HTTP")
        # Loopback passes the transport check, but still needs the console code.
        refusal = guest(
            ctid, "curl", "-sS", "-w", "\n%{http_code}",
            "-H", "Origin: http://127.0.0.1", "-H", "Content-Type: application/json",
            "--data", "{}", "http://127.0.0.1/api/v1/setup/restore/inspect",
        ).stdout
        body, status_code = refusal.rsplit("\n", 1)
        require(status_code == "401" and json.loads(body)["code"] == "recovery_code_invalid",
                "Loopback restore still requires the private recovery code")
    result = request(base, "/api/v1/setup/home", "POST", {
        "serverName": "communico-install.invalid",
        "publicUrl": "https://communico-install.invalid",
        "username": "tester",
        "displayName": "Install Test",
        "password": PASSWORD,
        "adminBind": "0.0.0.0",
        "adminPort": LEGACY_PORT if legacy else 80,
        "mediaCacheBytes": 0,
        "allowUnencryptedCreation": False,
        "federationEnabled": False,
    })
    require(result["ok"], "Home wizard succeeds")
    admin_base = with_port(base, LEGACY_PORT) if legacy else base
    wait_ready(admin_base)
    login(admin_base)
    token = matrix_login(base)
    room = request(matrix_base(base), "/_matrix/client/v3/createRoom", "POST", {
        "preset": "private_chat",
        "initial_state": [{"type": "m.room.encryption", "state_key": "",
                           "content": {"algorithm": "m.megolm.v1.aes-sha2"}}],
    }, token)["room_id"]
    path = "/_matrix/client/v3/rooms/" + quote(room, safe="") + "/state/m.room.topic"
    request(matrix_base(base), path, "PUT", {"topic": TOPIC}, token)
    (state / "fixture.json").write_text(json.dumps({
        "room": room, "legacy": legacy, "snapshot": snapshot(ctid),
    }))
    os.chmod(state / "fixture.json", 0o600)
    if not legacy:
        require_current_release(ctid)
        check_backups(base, ctid)
    print("ok: wizard, first account and Matrix room are usable")


def kept(base, state, ctid):
    fixture = json.loads((state / "fixture.json").read_text())
    admin_base = with_port(base, LEGACY_PORT) if fixture["legacy"] else base
    wait_ready(admin_base)
    login(admin_base)
    token = matrix_login(base)
    path = "/_matrix/client/v3/rooms/" + quote(fixture["room"], safe="") + "/state/m.room.topic"
    require(request(matrix_base(base), path, token=token)["topic"] == TOPIC, "Stored Matrix room state survives")
    require(snapshot(ctid) == fixture["snapshot"], "Service, drop-ins and saved configuration survive")
    if binary_version(ctid) != "communico 0.1.3":
        check_backups(admin_base, ctid)
    print("ok: first account and stored Matrix room state survive")


def snapshot(ctid):
    # Byte/mode/owner preservation of operator inputs, not live database hashes.
    paths = [UNIT, CONFIG]
    listing = guest(ctid, "find", "/etc/systemd/system/communico.service.d",
                    "-type", "f", "-print", check=False)
    paths.extend(listing.stdout.splitlines())
    result = {}
    for path in paths:
        content = guest(ctid, "cat", path).stdout
        mode = guest(ctid, "stat", "-c", "%a:%u:%g", path).stdout
        result[path] = [hashlib.sha256(content.encode()).hexdigest(), mode]
    return result


def final(base, state, ctid):
    fixture = json.loads((state / "fixture.json").read_text())
    if fixture["legacy"]:
        before = snapshot(ctid)
        result = guest(ctid, "update", "--clean")
        require("Updated successfully!" in result.stdout, "Forced upgrade completes")
        require(snapshot(ctid) == before, "Upgrade preserves unit, override and config")
        require_current_release(ctid)
        kept(base, state, ctid)
        print("ok: real v0.1.3 Home upgrades with its port, account, room and settings intact")
    else:
        # Change only the one saved port in this known wizard-generated fixture.
        # Python runs on the CI VM, not as an application dependency in the LXC.
        original = guest(ctid, "cat", CONFIG).stdout
        pattern = r"(?m)(^\[admin\.http\]\n(?:(?!\[)[^\n]*\n)*?^port\s*=\s*)80(?=\s*$)"
        changed, count = re.subn(pattern, lambda match: match[1] + str(SAVED_PORT), original)
        require(count == 1, "One saved TOML Admin port")
        guest(ctid, "sh", "-c", 'printf "%s" "$1" > "$2"', "_", changed, CONFIG)
        guest(ctid, "systemctl", "restart", "communico")
        changed_base = with_port(base, SAVED_PORT)
        wait_ready(changed_base)
        login(changed_base)
        check_backups(changed_base, ctid)
        require(guest(ctid, "cat", CONFIG).stdout == changed, "Restart leaves wizard-saved port intact")
        print("ok: saved Admin port is respected after restart, without an environment override")


def main():
    action, base, directory, ctid = sys.argv[1:]
    functions = {"create": create, "kept": kept, "final": final}
    functions[action](base, Path(directory), ctid)


if __name__ == "__main__":
    main()
