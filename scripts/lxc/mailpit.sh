#!/usr/bin/env bash
REPO_BASE="${REPO_BASE:-https://raw.githubusercontent.com/scripts-underground/proxmox/main}"

# Copyright (c) 2021-2026 community-scripts ORG
# Author: MickLesk (CanbiZ)
# Author: Alex Indigo (alexindigo)
# License: MIT | https://raw.githubusercontent.com/scripts-underground/proxmox/main/LICENSE
# Source: https://mailpit.axllent.org/

# shellcheck disable=SC2034
APP="Mailpit"
var_tags="${var_tags:-email;development;developer-tools}"
var_cpu="${var_cpu:-1}"
var_ram="${var_ram:-512}"
var_disk="${var_disk:-2}"
var_os="${var_os:-debian}"
var_version="${var_version:-13}"
var_arm64="${var_arm64:-yes}"
var_unprivileged="${var_unprivileged:-1}"

# Install and frozen update both carry the same definition-only app recipe.
var_lxc_mailpit_recipe=$(
  cat << 'MAILPIT_RECIPE'
#!/usr/bin/env bash

mailpit_checker_contents() {
  local shared
  shared=$(svc_activation_probe_contents) || return "$?"
  if [[ "$shared" != *$'\n# End svc_activation_probe_contents' ]]; then
    printf 'Mailpit activation: incomplete shared probe definitions.\n' >&2
    return 65
  fi
  printf '%s\n' "$shared" || return "$?"
  cat << 'MAILPIT_CHECKER'
from contextlib import nullcontext
from functools import partial
import datetime
import http.client
from typing import Literal, NamedTuple
from unicodedata import normalize
from urllib.parse import urlsplit


# cmd/root.go, v1.35.1: flags consume native environment defaults, then
# pflag applies the last occurrence (without splitting a single argv element).
SETTINGS = {
    "listen": ("MP_UI_BIND_ADDR", "[::]:8025"),
    "smtp": ("MP_SMTP_BIND_ADDR", "[::]:1025"),
    "pop3": ("MP_POP3_BIND_ADDR", "[::]:1110"),
    "webroot": ("MP_WEBROOT", "/"),
    "allowed-hosts": ("MP_ALLOWED_HOSTS", ""),
    "ui-tls-cert": ("MP_UI_TLS_CERT", ""),
    "ui-tls-key": ("MP_UI_TLS_KEY", ""),
    "smtp-tls-cert": ("MP_SMTP_TLS_CERT", ""),
    "smtp-tls-key": ("MP_SMTP_TLS_KEY", ""),
    "smtp-require-tls": ("MP_SMTP_REQUIRE_TLS", False),
    "smtp-require-starttls": ("MP_SMTP_REQUIRE_STARTTLS", False),
    "smtp-auth-file": ("MP_SMTP_AUTH_FILE", ""),
    "smtp-auth-allow-insecure": ("MP_SMTP_AUTH_ALLOW_INSECURE", False),
    "pop3-auth-file": ("MP_POP3_AUTH_FILE", ""),
    "pop3-tls-cert": ("MP_POP3_TLS_CERT", ""),
    "pop3-tls-key": ("MP_POP3_TLS_KEY", ""),
    "enable-prometheus": ("MP_ENABLE_PROMETHEUS", ""),
}
OTHER_BOOLS = frozenset("""
    disable-wal disable-version-check disable-auto-vacuum use-message-dates
    ignore-duplicate-ids quiet verbose help block-remote-css-and-fonts
    allow-internal-http-requests disable-link-check-rate-limit
    allow-untrusted-tls disable-http-compression hide-delete-all-button
    send-api-auth-accept-any smtp-auth-accept-any smtp-tls-session-tickets
    smtp-strict-rfc-headers smtp-ignore-rejected-recipients smtp-disable-rdns
    smtp-relay-all enable-chaos tags-title-case tags-username
""".split())
OTHER_VALUES = frozenset("""
    database compression label tenant-id max max-age max-message-size log-file
    ui-auth-file api-cors enable-spamassassin enable-rspamd send-api-auth-file
    smtp-max-recipients smtp-allowed-recipients smtp-relay-config
    smtp-relay-matching smtp-forward-config chaos-triggers tag tags-config
    tags-disable webhook-url webhook-limit webhook-delay
""".split())
SHORTS = dict(zip("hldmqvst", ("help", "listen", "database", "max",
                              "quiet", "verbose", "smtp", "tag")))


def cli_boolean(value):
    if value in ("1", "t", "T", "true", "TRUE", "True"):
        return True
    if value in ("0", "f", "F", "false", "FALSE", "False"):
        return False
    raise Inconclusive("invalid native boolean")


def cli_flag(name, value, args, result):
    boolean = name in OTHER_BOOLS or isinstance(result.get(name), bool)
    if not boolean and name not in result and name not in OTHER_VALUES:
        raise Inconclusive("unrecognized native argument")
    if value is None:
        value = "true" if boolean else next(args, None)
    if value is None:
        raise Inconclusive("missing native argument")
    if name in result:
        result[name] = cli_boolean(value) if boolean else value


def effective_settings(argv, env):
    result = {
        flag: (env.get(key, "").lower() in {"1", "true", "yes"}
               if isinstance(default, bool) else env.get(key) or default)
        for flag, (key, default) in SETTINGS.items()
    }
    args = iter(argv[1:])
    for arg in args:
        if arg == "--":
            break
        if arg.startswith("--"):
            name, equals, value = arg[2:].partition("=")
            cli_flag(name, value if equals else None, args, result)
        elif arg.startswith("-") and arg != "-":
            shorts = arg[1:]
            while shorts:
                name = SHORTS.get(shorts[0], "")
                shorts = shorts[1:]
                if shorts.startswith("=") and len(shorts) > 1:
                    cli_flag(name, shorts[1:], args, result)
                    break
                if name in OTHER_BOOLS:
                    cli_flag(name, None, args, result)
                else:
                    cli_flag(name, shorts or None, args, result)
                    break
    return result


def ready_path(value):
    if not re.fullmatch(r"[0-9a-zA-Z/_.@-]*", value):
        raise Inconclusive("invalid webroot")
    return clean_path("/" + value).rstrip("/") + "/readyz"


def parse_bind(value, unix=True):
    match = re.fullmatch(r"unix:(.*):([0-7]{3,4})", value) if unix else None
    if match:
        return clean_path(match[1])
    host, separator, port = value.rpartition(":")
    if not separator or ":" in host and not host.startswith("["):
        raise Inconclusive("invalid listener address")
    if host.startswith("[") and host.endswith("]"):
        host = host[1:-1]
    try:
        port = int(port) if re.fullmatch(r"[0-9]*", port) and port else (
            socket.getservbyname(port, "tcp") if port else 0)
    except OSError:
        raise Inconclusive("unknown listener port") from None
    if not 0 <= port <= 65535:
        raise Inconclusive("invalid listener port")
    return host, port


def native_sans(value):
    domains = list(dict.fromkeys(part.strip().lower() for part in value[5:].split(",") if part.strip()))
    return tuple(("IP Address", ip) if (ip := literal_ip(domain.strip("[]"))) else ("DNS", domain)
                 for domain in domains)


def cert_in_invocation(fd, info, uid, start):
    if (info.st_uid != uid or not stat.S_ISREG(info.st_mode)
            or stat.S_IMODE(info.st_mode) != 0o600 or info.st_nlink != 1
            or info.st_ctime_ns < start):
        return False
    birth = subprocess.run(["stat", "-Lc", "%w", "--", f"/proc/self/fd/{fd}"],
                           capture_output=True, timeout=1, pass_fds=(fd,),
                           text=True, check=True).stdout.strip()
    if birth == "-":
        raise Inconclusive("generated public certificate birth time unavailable")
    return int(datetime.datetime.fromisoformat(birth).timestamp() * 10**9) >= start


def generated_candidates(process, configured):
    expected = tuple(sorted(native_sans(configured), key=lambda name: name[0]))
    if not expected:
        raise Inconclusive("native generated certificate lacks names")
    # Go os.TempDir on Linux returns TMPDIR, or /tmp when unset/empty.
    path = process.env.get("TMPDIR") or "/tmp"
    boot = time.time_ns() - time.clock_gettime_ns(time.CLOCK_BOOTTIME)
    start = boot + process.start * 10**9 // os.sysconf("SC_CLK_TCK")
    found = []
    directory = process.open_path(path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        for name in os.listdir(directory):
            if not re.fullmatch(r"\.mailpit-[0-9]+-public\.pem", name):
                continue
            fd = os.open(name, os.O_PATH | os.O_NOFOLLOW, dir_fd=directory)
            try:
                info = os.fstat(fd)
                if not cert_in_invocation(fd, info, process.uid, start):
                    continue
                file = posixpath.join(path, name)
                pem, identity = public_certificate(process, file, generated=True)
                if identity != certificate_identity(info):
                    raise Inconclusive("generated public certificate changed")
                # Go writes DNS SANs first, then IP SANs in their original order.
                if cert_sans(pem) == expected:
                    found.append((file, pem, identity, True))
            finally:
                os.close(fd)
    finally:
        os.close(directory)
    if not found:
        raise Inconclusive("cannot attribute generated public certificate to this start")
    return found


UNSAFE_HTTP_REFERENCE = re.compile(r"[\x00-\x20\x7f/\\?#@]")
HTTP_AUTHORITY_SYNTAX = ":[]"
# Go's strings.TrimSpace, used by Mailpit before interpreting native entries.
NATIVE_WHITESPACE = "\t\n\v\f\r \x85\xa0\u1680\u2000\u2001\u2002\u2003\u2004\u2005\u2006\u2007\u2008\u2009\u200a\u2028\u2029\u202f\u205f\u3000"


class HTTPReference(NamedTuple):
    kind: Literal["concrete", "wildcard", "invalid"]
    reference: str | None = None
    authority: str | None = None
    original: str | None = None


def parse_http_reference(token, *, host_only=False):
    invalid = HTTPReference("invalid", original=token)
    authority = token.strip(NATIVE_WHITESPACE)
    if not host_only:
        authority = re.sub(r"^https?://", "", authority, count=1)
    normalized = normalize("NFKC", authority)
    if (not authority or UNSAFE_HTTP_REFERENCE.search(authority)
            or UNSAFE_HTTP_REFERENCE.search(normalized)
            or any(normalized.count(char) != authority.count(char)
                   for char in HTTP_AUTHORITY_SYNTAX)):
        return invalid

    # Bare IPv6 contains URL structural colons but is a native host form.
    try:
        ip = ipaddress.ip_address(authority)
    except ValueError:
        ip = None
    host = authority
    if ip is None:
        try:
            parsed = urlsplit("//" + authority)
            port = parsed.port
            host = parsed.hostname
            if (not host or parsed.netloc != authority or parsed.username is not None
                    or (host_only and port is not None)):
                return invalid
            bracketed = authority.startswith("[")
            complete = f"[{host}]" if bracketed else host
            if port is not None:
                complete += ":" + authority.rpartition(":")[2]
            # Require every byte to belong to the parsed host or numeric port.
            # In particular, an empty port or a stray bracket suffix is not absent.
            if complete.lower() != authority.lower():
                return invalid
            if bracketed:
                ip = ipaddress.IPv6Address(host)
        except ValueError:
            return invalid
    if ip is not None:
        # ipaddress permits opaque IPv6 scope IDs. Check their framing before
        # literal_ip drops the scope for certificate matching.
        zone = normalize("NFKC", host.partition("%")[2])
        if any(char in zone for char in HTTP_AUTHORITY_SYNTAX + "%*"):
            return invalid
        name = literal_ip(host)
        return HTTPReference("concrete", name, f"[{name}]" if ":" in name else name)

    try:
        name = host.encode("idna").decode("ascii").lower().rstrip(".")
    except UnicodeError:
        return invalid
    if not name or UNSAFE_HTTP_REFERENCE.search(name) or any(char in name for char in HTTP_AUTHORITY_SYNTAX):
        return invalid
    if "*" in host:
        return HTTPReference("wildcard")
    if "*" in name:
        return invalid
    return HTTPReference("concrete", name, name)


def reference_names(allowed, configured):
    references = [parse_http_reference(token) for token in re.split("[, ]", allowed)
                  if token.strip(NATIVE_WHITESPACE)]
    if all(ref.kind == "wildcard" for ref in references) and configured.startswith("sans:"):
        references = [parse_http_reference(token, host_only=True) for token in configured[5:].split(",")
                      if token.strip(NATIVE_WHITESPACE)]
    return tuple(dict.fromkeys(ref for ref in references if ref.kind != "wildcard"))


def native_reference_names(configured):
    if not configured.startswith("sans:"):
        return ()
    return tuple(dict.fromkeys(name for _, name in native_sans(configured) if "*" not in name))


@contextmanager
def protocol_probes(process, configured, names, probe, **kwargs):
    if not configured:
        yield (partial(probe, tls=None, name=None, **kwargs),), None
        return
    configured = os.fspath(configured)
    if configured.startswith("sans:"):
        candidates = generated_candidates(process, configured)
    else:
        # Mailpit applies filepath.Clean to its explicit TLS paths.
        configured = clean_path(configured)
        pem, identity = public_certificate(process, configured)
        candidates = [(configured, pem, identity, False)]
    with (public_trust_view(process) if names else nullcontext()) as trust:
        tls = TLSProbe(process, candidates, trust)
        yield tuple(partial(probe, tls=tls, name=name, **kwargs) for name in (names or (None,))), tls


def probe_http(sock, path, host):
    sock.sendall(f"GET {path} HTTP/1.1\r\nHost: {host}\r\nConnection: close\r\n\r\n".encode("ascii"))
    with http.client.HTTPResponse(sock) as response:
        response.begin()
        if response.status != 200 or response.read(1):
            raise NotReady("HTTP readiness did not return the native empty 200 response")


def smtp_reply(readline, expected):
    extensions = []
    code = str(expected).encode("ascii")
    while True:
        line = readline(513)
        if (len(line) > 512 or not line.endswith(b"\r\n") or line[:3] != code
                or line[3:4] not in (b" ", b"-")):
            raise NotReady("SMTP response has unexpected framing or status")
        extensions.append(line[4:-2].split(None, 1)[0].upper() if line[4:-2].strip() else b"")
        if line[3:4] == b" ":
            return extensions


def smtp_session(sock, starttls):
    with sock.makefile("rb") as reader:
        smtp_reply(reader.readline, 220)
        sock.sendall(b"EHLO localhost\r\n")
        extensions = smtp_reply(reader.readline, 250)
        if starttls:
            if b"STARTTLS" not in extensions[1:]:
                raise NotReady("SMTP did not offer configured STARTTLS")
            sock.sendall(b"STARTTLS\r\n")
            smtp_reply(reader.readline, 220)
        else:
            sock.sendall(b"QUIT\r\n")
            smtp_reply(reader.readline, 221)


def probe_smtp(sock, tls, name, starttls):
    if tls and not starttls:
        with tls.wrap(sock, name) as stream:
            smtp_session(stream, False)
    else:
        smtp_session(sock, starttls)
        if starttls:
            with tls.wrap(sock, name) as stream, stream.makefile("rb") as reader:
                stream.sendall(b"EHLO localhost\r\n")
                smtp_reply(reader.readline, 250)
                stream.sendall(b"QUIT\r\n")
                smtp_reply(reader.readline, 221)


def pop3_reply(reader):
    reply = reader.readline()
    if not reply.endswith(b"\r\n"):
        raise NotReady("POP3 response has unexpected framing")
    return reply[:-2]


def pop3_session(sock):
    with sock.makefile("rb") as reader:
        if not re.fullmatch(rb"\+OK Mailpit(?: \([^\r\n]*\))? POP3 server", pop3_reply(reader)):
            raise NotReady("POP3 greeting is not Mailpit's")
        sock.sendall(b"CAPA\r\n")
        if pop3_reply(reader) != b"+OK capability list follows":
            raise NotReady("POP3 CAPA was not accepted")
        implementation = False
        while (capability := pop3_reply(reader)) != b".":
            implementation |= capability == b"IMPLEMENTATION Mailpit"
        if not implementation:
            raise NotReady("POP3 does not identify Mailpit in CAPA")
        sock.sendall(b"QUIT\r\n")
        if pop3_reply(reader) != b"+OK goodbye":
            raise NotReady("POP3 QUIT was not accepted")


def probe_pop3(sock, tls, name):
    if tls:
        with tls.wrap(sock, name) as stream:
            pop3_session(stream)
    else:
        pop3_session(sock)


def probe_metrics(sock):
    sock.sendall(b"GET /metrics HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n")
    with http.client.HTTPResponse(sock) as response:
        response.begin()
        if (response.status != 200
                or response.getheader("Content-Type") != "text/plain; version=0.0.4; charset=utf-8"):
            raise NotReady("Prometheus did not return Mailpit's metrics response")
        for line in response:
            if re.fullmatch(rb"mailpit_uptime_seconds [^ \r\n]+\n", line):
                return
    raise NotReady("Prometheus did not expose the Mailpit uptime metric")


def terminal_probe_error(error):
    if isinstance(error, (Inconclusive, ssl.SSLCertVerificationError)):
        return True
    # A plaintext sibling or a peer that closed before speaking TLS is a
    # candidate miss. Other TLS failures may describe the configured role.
    return (isinstance(error, ssl.SSLError) and not isinstance(error, ssl.SSLEOFError)
            and error.reason not in ("WRONG_VERSION_NUMBER", "HTTP_REQUEST", "UNKNOWN_PROTOCOL"))


def verify_unix_listener(process, path, identity):
    fd = process.open_path(path, os.O_PATH)
    try:
        info = os.fstat(fd)
    finally:
        os.close(fd)
    if identity != (info.st_dev, info.st_ino):
        raise NotReady("Unix listener changed")


def probe_listener(process, bind, probes, excluded):
    unix = isinstance(bind, str)
    candidates = (None,) if unix else tcp_candidates(process, bind)
    terminal, miss = None, None
    for candidate in candidates:
        if not unix and candidate[2] in excluded:
            continue
        for probe in probes:
            try:
                if unix:
                    sock, identity = connect_unix(process, bind)
                else:
                    sock = connect_tcp(process, candidate)
                with sock:
                    probe(sock)
            except (NotReady, ConnectionError, TimeoutError, http.client.HTTPException,
                    Inconclusive, ssl.SSLError) as error:
                if terminal is None and terminal_probe_error(error):
                    terminal = error
                miss = error
                continue
            if unix:
                verify_unix_listener(process, bind, identity)
                return None
            if candidate not in tcp_candidates(process, bind):
                raise NotReady("TCP listener changed")
            return candidate[2]
    if terminal is not None:
        raise terminal
    if unix and miss is not None:
        if isinstance(miss, ssl.SSLError):
            raise NotReady("Unix listener did not complete the configured TLS protocol") from None
        raise miss
    raise NotReady("no owned listener completed the configured protocol")


def http_authority(reference):
    if reference is None:
        return None, "localhost"
    if reference.kind != "concrete":
        raise Inconclusive("invalid HTTP TLS authority")
    return reference.reference, reference.authority


def http_probe(sock, tls, name, path):
    reference, host = http_authority(name)
    if tls:
        with tls.wrap(sock, reference) as stream:
            probe_http(stream, path, host)
    else:
        probe_http(sock, path, host)


def verify_ancillary(process, settings, excluded):
    pop3 = None
    if settings["pop3"] and (settings["pop3-auth-file"] or process.env.get("MP_POP3_AUTH")):
        pop3 = parse_bind(settings["pop3"], unix=False)
        if not tcp_candidates(process, pop3):
            raise NotReady("configured POP3 listener is not bound")
    configured = settings["pop3-tls-cert"] if pop3 else ""
    roles, modes = [], []
    with protocol_probes(process, configured, native_reference_names(configured), probe_pop3) as (pop3_probes, pop3_tls):
        if pop3:
            excluded.add(probe_listener(process, pop3, pop3_probes, excluded))
            roles.append("POP3")
        if settings["enable-prometheus"].strip().lower() not in ("", "false", "true"):
            metrics = parse_bind(settings["enable-prometheus"], unix=False)
            excluded.add(probe_listener(process, metrics, (probe_metrics,), excluded))
            roles.append("Prometheus")
        if pop3_tls:
            pop3_tls.verify_files()
            modes.append(tls_mode(pop3_tls))
    return roles, modes


def tls_mode(tls):
    return "hostname" if tls.context.check_hostname else "local certificate pin"


def check_process(process):
    settings = effective_settings(process.argv, process.env)
    http = parse_bind(settings["listen"], unix=not settings["ui-tls-cert"])
    smtp = parse_bind(settings["smtp"])
    path = ready_path(settings["webroot"])
    process.enter_network()
    # Native config (including certificate generation) precedes listener
    # creation. Wait for those binds before reading the public inputs.
    for bind in (http, smtp):
        if not isinstance(bind, str) and not tcp_candidates(process, bind):
            raise NotReady("configured TCP listener is not bound")
    http_cert, smtp_cert = settings["ui-tls-cert"], settings["smtp-tls-cert"]
    http_names = reference_names(settings["allowed-hosts"], http_cert) if http_cert else ()
    smtp_names = native_reference_names(smtp_cert)
    # Mailpit supports optional STARTTLS when a cert is supplied. Observing
    # that configured TLS transport requires an upgrade even in optional mode.
    starttls = bool(smtp_cert and not settings["smtp-require-tls"])
    with (protocol_probes(process, http_cert, http_names, http_probe, path=path) as (http_probes, http_tls),
          protocol_probes(process, smtp_cert, smtp_names, probe_smtp, starttls=starttls) as (smtp_probes, smtp_tls)):
        http_id = probe_listener(process, http, http_probes, set())
        smtp_id = probe_listener(process, smtp, smtp_probes, {http_id})
        roles, ancillary_modes = verify_ancillary(process, settings, {http_id, smtp_id})
        modes = []
        for tls in (http_tls, smtp_tls):
            if tls:
                tls.verify_files()
                modes.append(tls_mode(tls))
        process.stable()
    result = "Mailpit HTTP/DB and SMTP verified"
    if roles:
        result += f" (also verified: {', '.join(roles)})"
    modes.extend(ancillary_modes)
    return result + (f" (TLS: {', '.join(modes)})" if modes else "")


def main():
    try:
        print(check_process(Process(int(sys.argv[1]), sys.argv[2])))
        return 0
    except (NotReady, TimeoutError, ConnectionError, http.client.HTTPException) as error:
        # Do not expose exception operands from socket or server input.
        detail = str(error) if isinstance(error, NotReady) else "protocol unavailable"
        print(f"Mailpit activation: {detail}", file=sys.stderr)
        return 1
    except FileNotFoundError:
        if not Path("/proc", sys.argv[1]).exists():
            return 1
        print("Mailpit activation: required local evidence unavailable", file=sys.stderr)
        return 65
    except (Inconclusive, OSError, ValueError, subprocess.SubprocessError, IndexError) as error:
        detail = str(error) if isinstance(error, Inconclusive) else "cannot verify local process or TLS configuration"
        print(f"Mailpit activation: {detail}", file=sys.stderr)
        return 65


if __name__ == "__main__":
    sys.exit(main())
MAILPIT_CHECKER
}

mailpit_publish_file() (
  local path=$1 kind=$2 stage
  stage=$(mktemp "${path}.XXXXXXXX") || return "$?"
  trap 'rm -f -- "$stage"' EXIT
  cat > "$stage" || return "$?"
  [[ -s "$stage" ]] || return 65
  case "$kind" in
    recipe)
      bash -n "$stage" || return "$?"
      bash -c 'source "$1" && declare -F mailpit_activation_probe >/dev/null' bash "$stage" || return "$?"
      ;;
    checker)
      /usr/bin/python3 -I -c 'import sys; compile(open(sys.argv[1], "rb").read(), sys.argv[1], "exec")' "$stage" || return "$?"
      ;;
  esac
  if [[ -f "$path" && ! -L "$path" ]] && [[ $(stat -c '%u:%g:%a:%h' "$path") == 0:0:644:1 ]] &&
    cmp -s -- "$path" "$stage"; then
    return 0
  fi
  chmod 0644 -- "$stage" || return "$?"
  mv -Tf -- "$stage" "$path"
)

mailpit_prepare_activation() {
  local manual checker
  checker=$(mailpit_checker_contents) || return "$?"
  manual=$(apt-mark showmanual python3 openssl) || return "$?"
  if [[ "$manual" != *python3* || "$manual" != *openssl* ]]; then
    $STD apt install -y python3 openssl || return "$?"
  fi
  install -d -- /usr/local/lib || return "$?"
  mailpit_publish_file /usr/local/lib/mailpit-activation.py checker <<< "$checker" || return "$?"
  mailpit_publish_file /usr/local/lib/mailpit-activation.sh recipe <<< "$var_lxc_mailpit_recipe" || return "$?"
}

mailpit_activation_probe() {
  local status=0 cleanup=0 scratch verdict
  mailpit_probe_verdict=''
  scratch=$(mktemp -d -- "${TMPDIR:-/tmp}/mailpit-probe.XXXXXXXX") || {
    status=$?
    printf 'Mailpit activation: cannot create probe scratch (status %s).\n' "$status" >&2
    if [[ "$status" == 1 ]]; then return 69; fi
    return "$status"
  }
  verdict=$(TMPDIR="$scratch" timeout -k1s "${3}s" /usr/bin/python3 -I /usr/local/lib/mailpit-activation.py "$1" "$2") || status=$?
  # The timed child cannot unwind its trust view when killed. Its caller owns
  # this exact directory and removes it only after timeout has returned.
  rm -rf -- "$scratch" 2> /dev/null || cleanup=$?
  if [[ "$cleanup" != 0 ]]; then
    printf 'Mailpit activation: probe scratch removal failed (child status %s; cleanup status %s).\n' "$status" "$cleanup" >&2
    if [[ "$cleanup" == 1 ]]; then return 69; fi
    return "$cleanup"
  fi
  [[ "$status" != 124 ]] || return 1
  if [[ "$status" == 0 ]]; then mailpit_probe_verdict=$verdict; fi
  return "$status"
}
MAILPIT_RECIPE
)

# Present only in current source, never as a dependency of a frozen command.
mailpit_publish_source_updater() {
  local install_helper_sha256=''
  if ! declare -F load_lxc_update_helpers publish_lxc_update_bundle > /dev/null; then
    msg_error "Mailpit source update requires matching current source and LXC bundle support."
    return 65
  fi
  load_lxc_update_helpers install_helper_sha256 || return "$?"
  if ! declare -F svc_activation_check svc_activation_wait svc_activation_probe_contents > /dev/null; then
    msg_error "Mailpit source update requires the LXC activation helpers."
    return 65
  fi
  publish_lxc_update_bundle --install-helper-sha256 "$install_helper_sha256" update_script --script-id mailpit -- \
    --requirements "$LXC_REQUIRED_CPU" "$LXC_REQUIRED_RAM" --
}

function install_script() {
  local arch mailpit_probe_verdict
  # shellcheck source=/dev/null
  source /dev/stdin <<< "$var_lxc_mailpit_recipe" || return "$?"
  mailpit_prepare_activation
  arch=$(get_system_arch)

  msg_info "Preparing Mailpit Account and State"
  if ! id -u mailpit > /dev/null 2>&1; then
    useradd --system --user-group --home-dir /var/lib/mailpit --shell /usr/sbin/nologin mailpit
  fi
  install -d -m 0750 -o mailpit -g mailpit /var/lib/mailpit /var/lib/mailpit/tmp
  install -d -m 0750 -o root -g root /etc/mailpit
  msg_ok "Prepared Mailpit Account and State"

  install -d -m 0755 -o root -g root /opt/mailpit
  _gh_deploy_archive_binary mailpit axllent/mailpit latest /opt/mailpit/mailpit \
    "mailpit-linux-${arch}.tar.gz" mailpit

  msg_info "Creating Mailpit Service"
  if [[ ! -e /etc/mailpit/mailpit.env ]]; then
    (
      umask 027
      cat << 'EOF' > /etc/mailpit/mailpit.env
MP_DATABASE=/var/lib/mailpit/mailpit.db
MP_UI_BIND_ADDR=0.0.0.0:80
MP_SMTP_BIND_ADDR=0.0.0.0:25
MP_DISABLE_VERSION_CHECK=true
EOF
    )
  fi
  cat << 'EOF' > /etc/systemd/system/mailpit.service
[Unit]
Description=Mailpit SMTP capture server
After=network.target

[Service]
User=mailpit
Group=mailpit
WorkingDirectory=/var/lib/mailpit
Environment=TMPDIR=/var/lib/mailpit/tmp
EnvironmentFile=/etc/mailpit/mailpit.env
ExecStart=/opt/mailpit/mailpit
AmbientCapabilities=CAP_NET_BIND_SERVICE
CapabilityBoundingSet=CAP_NET_BIND_SERVICE
NoNewPrivileges=true
Restart=on-failure

[Install]
WantedBy=multi-user.target
EOF
  # The stock Debian template enables loopback-only Postfix on SMTP port 25.
  if [[ $(dpkg-query -W -f='${db:Status-Status}' postfix 2> /dev/null) == installed ]]; then
    local postfix_interfaces
    postfix_interfaces=$(postconf -h inet_interfaces)
    if [[ "$postfix_interfaces" == loopback-only ]]; then
      systemctl disable --now postfix.service
    fi
  fi
  systemctl enable -q --now mailpit
  svc_activation_wait mailpit.service /opt/mailpit/mailpit mailpit_activation_probe
  msg_ok "$mailpit_probe_verdict"
  msg_ok "Created Mailpit Service"
}

function post_install_script() {
  echo -e "${INFO}${YW}Mailpit web inbox:${CL} ${GATEWAY}${BGN}http://${IP}${CL}"
  echo -e "${INFO}${YW}SMTP server:${CL} ${GATEWAY}${BGN}${IP}:25${CL}"
}

function update_script() {
  header_info
  check_container_storage || return "$?"
  check_container_resources || return "$?"

  if [[ ! -d /opt/mailpit || ! -f /etc/mailpit/mailpit.env ]]; then
    msg_error "No ${APP} Installation Found!"
    return 1
  fi

  if declare -F mailpit_publish_source_updater > /dev/null; then
    mailpit_publish_source_updater || return "$?"
  fi

  # shellcheck source=/dev/null
  source /dev/stdin <<< "$var_lxc_mailpit_recipe" || return "$?"
  mailpit_prepare_activation || return "$?"
  local arch status=0 mailpit_probe_verdict
  local UPDATE_FORCE="${UPDATE_FORCE:-0}" FORCE_DEPLOY="${FORCE_DEPLOY:-0}"
  if svc_activation_check mailpit.service /opt/mailpit/mailpit mailpit_activation_probe; then
    :
  else
    status=$?
    [[ "$status" == 1 ]] || return "$status"
    UPDATE_FORCE=1 FORCE_DEPLOY=1
  fi
  if check_for_gh_release "mailpit" "axllent/mailpit"; then
    arch=$(get_system_arch) || return "$?"
    _gh_deploy_archive_binary mailpit axllent/mailpit "$CHECK_UPDATE_RELEASE" /opt/mailpit/mailpit \
      "mailpit-linux-${arch}.tar.gz" mailpit || return "$?"

    msg_info "Restarting Mailpit"
    systemctl restart mailpit || return "$?"
    svc_activation_wait mailpit.service /opt/mailpit/mailpit mailpit_activation_probe || return "$?"
    msg_ok "$mailpit_probe_verdict"
    msg_ok "Updated Mailpit"
  else
    status=$?
    [[ "$status" == 1 ]] || return "$status"
    svc_activation_check mailpit.service /opt/mailpit/mailpit mailpit_activation_probe || return "$?"
  fi
}

# shellcheck disable=SC1090
source <(curl -fsSL "$REPO_BASE/misc/bootstrap/lxc") --script-id "mailpit" -- "$@"
