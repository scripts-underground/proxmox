#!/usr/bin/env python3
"""Native consumers of the published Altay executable, only in the CI VM."""
import base64
import hashlib
from http.cookiejar import CookieJar
import json
import os
from pathlib import Path
import re
import ssl
import subprocess
import sys
import time
from urllib.error import HTTPError, URLError
from urllib.parse import urlsplit
from urllib.request import (
    build_opener, HTTPCookieProcessor, HTTPSHandler, ProxyHandler, Request,
)
import xml.etree.ElementTree as ET

NAME = "altay-install.example"
PASSWORD = "Altay-disposable-install-password"
USER = "tester"
DATA = "/var/lib/altay/selected"
CONFIG = "/etc/altay/operator/settings file.toml"
ENVIRONMENT = "/etc/altay/operator/environment"
DROPIN = "/etc/systemd/system/altay.service.d/operator.conf"
CERT = "/etc/altay/certificates"
EVENT = "Altay event kept"
CONTACT = "Altay Contact Kept"


def require(condition, description):
    if not condition:
        raise AssertionError(description)


def guest(ctid, *args, input=None, check=True, binary=False):
    result = subprocess.run(
        ["pct", "exec", ctid, "--", *args], input=input, capture_output=True,
        text=not binary, timeout=600,
    )
    if check and result.returncode:
        # Never print command arguments, setup journals, credentials or responses.
        raise RuntimeError(f"guest {args[0]} failed: status {result.returncode}")
    return result


def write_guest(ctid, path, text, owner="root:root", mode="0644"):
    guest(ctid, "sh", "-c", 'cat > "$1"', "_", path, input=text)
    guest(ctid, "chown", owner, path)
    guest(ctid, "chmod", mode, path)


def opener(context=None):
    return build_opener(
        ProxyHandler({}), HTTPCookieProcessor(CookieJar()),
        HTTPSHandler(context=context),
    )


def request(client, base, path, method="GET", body=None, headers=None):
    actual = dict(headers or {})
    if method not in ("GET", "HEAD"):
        actual["Origin"] = base
    if isinstance(body, dict):
        actual["Content-Type"] = "application/json"
        body = json.dumps(body)
    if isinstance(body, str):
        body = body.encode()
    try:
        with client.open(Request(base + path, data=body, headers=actual, method=method),
                         timeout=30) as response:
            return response.status, response.read(), response.headers
    except HTTPError as error:
        # This is synthetic fixture data, but do not leak it in exception traces.
        raise RuntimeError(f"{method} {path.split('?')[0]}: status {error.code}") from None


def api(client, base, path, method="GET", body=None):
    status, data, _ = request(client, base, "/api/v1" + path, method, body)
    return None if status == 204 else json.loads(data)


def wait_ready(base):
    deadline = time.monotonic() + 120
    while True:
        try:
            status, data, _ = request(opener(), base, "/health")
            require(status == 200 and data.strip() == b"ok", "Healthy readable database")
            return
        except (URLError, TimeoutError, ConnectionError, RuntimeError):
            require(time.monotonic() < deadline, "HTTP health becomes ready")
            time.sleep(1)


def tls_client(state, base):
    address = urlsplit(base).hostname
    hosts = Path("/etc/hosts")
    lines = [line for line in hosts.read_text().splitlines() if NAME not in line]
    hosts.write_text("\n".join(lines) + f"\n{address} {NAME}\n")
    context = ssl.create_default_context(cafile=str(state / "ca.pem"))
    require(context.check_hostname and context.verify_mode == ssl.CERT_REQUIRED,
            "TLS consumer requires CA trust and hostname verification")
    return opener(context), "https://" + NAME


def login(client, base):
    result = api(client, base, "/session", "POST", {
        "username": USER, "password": PASSWORD,
    })
    require(result["state"] == "signed-in" and result["installation"] == "service",
            "First admin can sign in to the packaged service")
    return result


def make_certificate(state, ctid):
    def openssl(*args):
        subprocess.run(["openssl", *args], cwd=state, capture_output=True,
                       check=True, timeout=60)

    openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-days", "2",
            "-subj", "/CN=Altay disposable CA", "-keyout", "ca.key",
            "-out", "ca.pem", "-addext", "basicConstraints=critical,CA:TRUE")
    openssl("req", "-newkey", "rsa:2048", "-nodes", "-subj", f"/CN={NAME}",
            "-keyout", "server.key", "-out", "server.csr")
    (state / "extensions").write_text(
        f"subjectAltName=DNS:{NAME}\nbasicConstraints=critical,CA:FALSE\n"
        "keyUsage=critical,digitalSignature,keyEncipherment\n"
        "extendedKeyUsage=serverAuth\n"
    )
    openssl("x509", "-req", "-in", "server.csr", "-CA", "ca.pem",
            "-CAkey", "ca.key", "-CAcreateserial", "-days", "2",
            "-extfile", "extensions", "-out", "server.pem")
    guest(ctid, "install", "-d", "-m", "0700", "-o", "altay", "-g", "altay", CERT)
    for source, target in (("server.pem", "fullchain.pem"), ("server.key", "privkey.pem")):
        write_guest(ctid, CERT + "/" + target, (state / source).read_text(), "altay:altay", "0600")


def settings(data):
    return (
        f'role = "home"\ndata = "{data}"\nname = "{NAME}"\n'
        f'[https]\ncertificate = "{CERT}/fullchain.pem"\nkey = "{CERT}/privkey.pem"\n'
        '[http]\nport = 80\n'
    )


def service_cli(ctid, *args):
    return guest(
        ctid, "systemd-run", "--quiet", "--wait", "--pipe", "--collect",
        "--expand-environment=no", "--property=Type=exec",
        "--property=User=altay", "--property=Group=altay",
        "--property=WorkingDirectory=/etc/altay/operator",
        "--property=Environment=ALTAY_INSTALLATION=service",
        f'--property=Environment="ALTAY_CONFIG={CONFIG}"',
        "--property=Environment=TMPDIR=/var/cache/altay/tmp",
        "--property=EnvironmentFile=" + ENVIRONMENT,
        "--property=UMask=0077", "--property=RuntimeMaxSec=300",
        "--", "/usr/local/bin/altay", *args,
    )


def snapshot(ctid):
    paths = [
        "/etc/systemd/system/altay.service", "/etc/altay/altay.toml",
        CONFIG, ENVIRONMENT, DROPIN, CERT + "/fullchain.pem", CERT + "/privkey.pem",
    ]
    result = {}
    for path in paths:
        raw = guest(ctid, "cat", path, binary=True).stdout
        metadata = guest(ctid, "stat", "-c", "%a:%u:%g:%i", path).stdout.strip()
        result[path] = [hashlib.sha256(raw).hexdigest(), metadata]
    return result


def require_service(ctid):
    uid = guest(ctid, "id", "-u", "altay").stdout.strip()
    pid = guest(ctid, "systemctl", "show", "-p", "MainPID", "--value", "altay").stdout.strip()
    require(uid not in ("0", "") and int(pid) > 0, "Altay has a non-root service process")
    proc = guest(ctid, "cat", f"/proc/{pid}/status").stdout
    require(re.search(rf"(?m)^Uid:\s+{uid}\s+{uid}\s+{uid}\s+{uid}$", proc),
            "Actual process uses the dedicated service UID")
    require(guest(ctid, "stat", "-c", "%a:%U:%G", "/var/lib/altay").stdout.strip()
            == "700:altay:altay", "Private state owner and mode")
    require(guest(ctid, "systemctl", "is-enabled", "altay").stdout.strip() == "enabled",
            "Service starts at boot")


def dav_headers(device):
    credentials = base64.b64encode(f"{USER}:{device}".encode()).decode()
    return {"Authorization": "Basic " + credentials}


def discover(client, base, kind, device):
    root = f"/dav/{kind}/{USER}/"
    headers = dav_headers(device) | {"Depth": "1", "Content-Type": "application/xml"}
    body = '<propfind xmlns="DAV:"><prop><resourcetype/></prop></propfind>'
    status, text, _ = request(client, base, root, "PROPFIND", body, headers)
    require(status == 207, f"{kind} are discoverable with the device password")
    hrefs = [node.text for node in ET.fromstring(text).iter("{DAV:}href")]
    found = [href for href in hrefs if href and href != root and href.startswith(root)]
    require(len(found) == 1, f"One initial {kind} collection")
    return found[0]


def item_body(kind, value):
    if kind == "event":
        return (
            "BEGIN:VCALENDAR\r\nVERSION:2.0\r\nPRODID:-//Altay install//EN\r\n"
            "BEGIN:VEVENT\r\nUID:altay-install-event\r\nDTSTAMP:20261231T120000Z\r\n"
            f"DTSTART:20270102T120000Z\r\nDTEND:20270102T130000Z\r\nSUMMARY:{value}\r\n"
            "END:VEVENT\r\nEND:VCALENDAR\r\n"
        )
    return f"BEGIN:VCARD\r\nVERSION:3.0\r\nUID:altay-install-contact\r\nFN:{value}\r\nN:Kept;Altay;;;\r\nEND:VCARD\r\n"


def put_items(client, base, fixture, event=EVENT, contact=CONTACT):
    for kind, value in (("event", event), ("contact", contact)):
        headers = dav_headers(fixture["device"])
        headers["Content-Type"] = "text/calendar" if kind == "event" else "text/vcard"
        status, _, _ = request(client, base, fixture[kind], "PUT", item_body(kind, value), headers)
        require(status in (201, 204), f"Device stores its {kind}")


def read_items(client, base, fixture, event=EVENT, contact=CONTACT):
    for kind, value, field in (("event", event, "SUMMARY"), ("contact", contact, "FN")):
        status, body, _ = request(client, base, fixture[kind], headers=dav_headers(fixture["device"]))
        require(status == 200 and f"{field}:{value}" in body.decode(),
                f"Consumer reads the expected {kind} value")


def create(base, state, ctid):
    state.mkdir(mode=0o700, parents=True)
    os.umask(0o077)
    require_service(ctid)
    status, page, headers = request(opener(), base, "/")
    require(status == 200 and "text/html" in headers.get("Content-Type", "")
            and b"<script" in page and b"Altay" in page, "Actual embedded browser app is served")
    journal = guest(ctid, "journalctl", "-u", "altay", "--no-pager", "-o", "cat").stdout
    codes = re.findall(r" setup code=(\S+)", journal)
    require(bool(codes), "Current setup code is available to the local operator")
    client = opener()
    first = api(client, base, "/setup", "POST", {
        "code": codes[-1],
        "person": {"name": "Install Test", "username": USER, "password": PASSWORD},
        "calendar": {"name": "Family", "color": "#2f7d6b"},
    })
    require(first["person"]["role"] == "admin", "Setup creates the first admin")
    collections = api(client, base, "/collections")
    require(len(collections) == 2 and any("events" in x["contents"] for x in collections)
            and any("contacts" in x["contents"] for x in collections),
            "Setup creates a calendar and address book")

    make_certificate(state, ctid)
    write_guest(ctid, "/etc/altay/altay.toml", settings("/var/lib/altay"))
    guest(ctid, "systemctl", "restart", "altay")
    wait_ready(base)
    client, https = tls_client(state, base)
    person = login(client, https)["person"]
    setup = api(client, https, "/devices", "POST", {"person": person["id"], "kind": "davx5"})
    require(setup["server"] == https + "/", "Device gets the native HTTPS address")
    fixture = {
        "device": setup["password"],
        "event": discover(client, https, "calendars", setup["password"]) + "kept.ics",
        "contact": discover(client, https, "contacts", setup["password"]) + "kept.vcf",
    }
    put_items(client, https, fixture)
    read_items(client, https, fixture)

    # Operator changes all three selectors. The default DB is absent afterwards:
    # using it by mistake cannot produce a backup that passes the restore proof.
    guest(ctid, "systemctl", "stop", "altay")
    guest(ctid, "install", "-d", "-m", "0700", "-o", "altay", "-g", "altay", DATA)
    guest(ctid, "sh", "-c",
          'for f in /var/lib/altay/altay.sqlite* /var/lib/altay/altay.lock; do '
          '[ ! -e "$f" ] || mv "$f" "$1/"; done', "_", DATA)
    guest(ctid, "install", "-d", "-m", "0755", "-o", "root", "-g", "root",
          "/etc/altay/operator", "/etc/systemd/system/altay.service.d")
    write_guest(ctid, CONFIG, settings(DATA))
    write_guest(ctid, ENVIRONMENT, 'ALTAY_HTTP_PORT="8097"\nUNRELATED_FILE="a b $literal"\n',
                "root:altay", "0640")
    write_guest(ctid, DROPIN,
                '[Service]\nWorkingDirectory=/etc/altay/operator\n'
                f'EnvironmentFile={ENVIRONMENT}\n'
                f'Environment="ALTAY_CONFIG={CONFIG}"\n'
                'Environment="UNRELATED_VALUE=space \\"quote\\" and \\\\slash $literal"\n')
    guest(ctid, "systemctl", "daemon-reload")
    guest(ctid, "systemctl", "start", "altay")
    changed = f"http://{urlsplit(base).hostname}:8097"
    wait_ready(changed)
    service_cli(ctid, "health")
    require(guest(ctid, "test", "-e", "/var/lib/altay/altay.sqlite", check=False).returncode != 0,
            "No default database masks a wrong updater context")
    fixture["snapshot"] = snapshot(ctid)
    (state / "fixture.json").write_text(json.dumps(fixture))
    os.chmod(state / "fixture.json", 0o600)
    kept(changed, state, ctid)
    print("ok: real setup, trusted HTTPS, device DAV and operator service context")


def kept(base, state, ctid):
    fixture = json.loads((state / "fixture.json").read_text())
    wait_ready(base)
    require_service(ctid)
    client, https = tls_client(state, base)
    login(client, https)
    read_items(client, https, fixture)
    service_cli(ctid, "health")
    require(snapshot(ctid) == fixture["snapshot"], "Config, units, drop-in and certificates retain bytes/metadata")
    print("ok: admin, calendar event, contact and operator context survive")


def restore_proof(base, state, ctid, fixture, backup):
    client, https = tls_client(state, base)
    login(client, https)
    put_items(client, https, fixture, "Changed after backup", "Changed After Backup")
    read_items(client, https, fixture, "Changed after backup", "Changed After Backup")
    guest(ctid, "systemctl", "stop", "altay")
    service_cli(ctid, "restore", backup)
    guest(ctid, "systemctl", "start", "altay")
    wait_ready(base)
    client, https = tls_client(state, base)
    login(client, https)
    read_items(client, https, fixture)
    before = guest(ctid, "find", DATA, "-maxdepth", "1", "-name", "before-restore-*.sqlite",
                   "-type", "f").stdout.splitlines()
    require(bool(before), "Native restore keeps the before-restore database")
    require(snapshot(ctid) == fixture["snapshot"], "Restore leaves settings and certificate files unchanged")


def final(base, state, ctid):
    fixture = json.loads((state / "fixture.json").read_text())
    backups = guest(ctid, "find", "/var/backups/altay", "-mindepth", "2",
                    "-name", "home.sqlite", "-type", "f").stdout.splitlines()
    require(bool(backups), "Forced updater created a native backup")
    restore_proof(base, state, ctid, fixture, backups[-1])
    manual = "/var/backups/altay/manual-install-test.sqlite"
    service_cli(ctid, "backup", manual)
    require(guest(ctid, "stat", "-c", "%a:%U:%G", manual).stdout.strip()
            == "600:altay:altay", "Active native backup is private and service-owned")
    restore_proof(base, state, ctid, fixture, manual)
    kept(base, state, ctid)
    print("ok: updater-selected and active native backups restore earlier event/contact values")


def main():
    action, base, directory, ctid = sys.argv[1:]
    {"create": create, "kept": kept, "final": final}[action](base, Path(directory), ctid)


if __name__ == "__main__":
    main()
