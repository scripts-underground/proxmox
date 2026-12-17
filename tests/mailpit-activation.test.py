#!/usr/bin/env python3
"""Test the actual Python checker baked in the Mailpit source recipe."""

import contextlib
from functools import partial
import io
import os
from pathlib import Path
import socket
import ssl
import subprocess
import tempfile
import threading
import time
import types
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
checker = subprocess.check_output(
    ["bash", "-c", """
        set -euo pipefail
        _INSTALL_DEFER_BOOTSTRAP=1
        curl() { :; }
        source "$1/misc/install.func"
        source "$1/scripts/lxc/mailpit.sh"
        source /dev/stdin <<< "$var_lxc_mailpit_recipe"
        mailpit_checker_contents
    """, "emit-checker", ROOT],
    timeout=10,
)
mp = types.ModuleType("mailpit_checker")
exec(compile(checker, "composed-mailpit-checker", "exec"), mp.__dict__)


@contextlib.contextmanager
def exchange(responder):
    server, client = socket.socketpair()
    with server, client:
        server.settimeout(2)
        client.settimeout(2)
        outcome = []

        def serve():
            try:
                responder(server)
            except Exception as error:
                outcome.append(error)

        thread = threading.Thread(target=serve)
        thread.start()
        try:
            yield client
        finally:
            client.close()
            thread.join()
            if outcome:
                raise outcome[0]


class ConfigTests(unittest.TestCase):
    def test_override_shorthand_and_space(self):
        settings = mp.effective_settings(
            ["mailpit", "-qvl[::1]:9000", "--smtp=unix:folder with spaces/smtp:660",
             "--webroot", "prefix/../keep", "--smtp-require-starttls=false",
             "-d", "file --listen", "--ui-tls-cert=dir/my cert.pem", "--",
             "--smtp=:9"],
            {"MP_SMTP_REQUIRE_STARTTLS": "yes", "MP_UI_BIND_ADDR": ":80",
             "MP_POP3_BIND_ADDR": "localhost:2110"},
        )
        self.assertEqual(settings["listen"], "[::1]:9000")
        self.assertEqual(settings["smtp"], "unix:folder with spaces/smtp:660")
        self.assertEqual(settings["ui-tls-cert"], "dir/my cert.pem")
        self.assertEqual(mp.ready_path(settings["webroot"]), "/keep/readyz")
        self.assertFalse(settings["smtp-require-starttls"])
        self.assertEqual(settings["pop3"], "localhost:2110")

    def test_listeners(self):
        self.assertEqual(mp.parse_bind("0.0.0.0:25"), ("0.0.0.0", 25))
        self.assertEqual(mp.parse_bind("[::1]:8025"), ("::1", 8025))
        self.assertEqual(mp.parse_bind("unix:some:path/socket:0600"), "some:path/socket")
        self.assertEqual(mp.parse_bind(":0"), ("", 0))
        self.assertEqual(mp.parse_bind("localhost:2525"), ("localhost", 2525))

    def test_sock_table_address_and_inode(self):
        tcp4 = mp.tcp_address("0100007F:0019", socket.AF_INET)
        tcp6 = mp.tcp_address("0000000000000000FFFF00000100007F:0019", socket.AF_INET6)
        self.assertEqual(tcp4, ("127.0.0.1", 25))
        self.assertEqual(tcp6, tcp4)
        rows = [(tcp4, ("0.0.0.0", 0), "0A", 17),
                (tcp4, ("0.0.0.0", 0), "0A", 18)]
        self.assertEqual(mp.owned_tcp(rows, {18}, "0A"), [rows[1]])

    def test_native_sans(self):
        self.assertEqual(mp.native_sans("sans: EXAMPLE.test, [::1],example.test,127.0.0.1"),
                         (("DNS", "example.test"), ("IP Address", "::1"),
                           ("IP Address", "127.0.0.1")))

    def test_reference_names_come_from_native_identity(self):
        for bind, allowed, cert, expected in (
            ("localhost:8443", "", "sans:mailpit.example.test", ("mailpit.example.test",)),
            ("127.0.0.1:8443", "", "sans:*.example.test", ()),
            ("localhost:8443", "", "certificate.pem", ()),
            (":8443", "*", "sans:*.example.test,[::1],127.0.0.1,[0:0:0:0:0:0:0:1],B.test,b.test",
             ("::1", "127.0.0.1", "b.test")),
            ("localhost:8443", "https://wrong.invalid:443", "sans:mailpit.example.test", ("wrong.invalid",)),
            (":8443", "https://Mailpit.Example.Test.:443 mailpit.example.test,[::1]:443,[0:0:0:0:0:0:0:1]",
             "sans:unused.test", ("mailpit.example.test", "::1")),
            (":8443", "good.example.test,bad/reference", "sans:unused.test",
             ("good.example.test", "bad/reference")),
            (":8443", ":443,good.example.test:port/path,[::1]/path,127.0.0.1%/path", "sans:unused.test",
             (":443", "good.example.test:port/path", "[::1]/path", "127.0.0.1%/path")),
        ):
            settings = mp.effective_settings(["mailpit", "--listen=" + bind, "--allowed-hosts=" + allowed,
                                              "--ui-tls-cert=" + cert], {})
            with self.subTest(bind=bind, cert=cert):
                references = mp.reference_names(settings["allowed-hosts"], settings["ui-tls-cert"])
                self.assertEqual(tuple(ref.reference or ref.original for ref in references), expected)

    def test_http_reference_selection_keeps_invalid_and_wildcard_distinct(self):
        for allowed, cert, expected in (
            ("*.test:443,*", "sans:example.test", (("concrete", "example.test"),)),
            ("*:443", "certificate.pem", ()),
            ("example.test:invalid,example.test:invalid,Example.Test:80,example.test",
             "sans:unused.test", (("invalid", "example.test:invalid"), ("concrete", "example.test"))),
            ("", "sans:*.test,*.test/segment,Example.Test",
             (("invalid", "*.test/segment"), ("concrete", "example.test"))),
            ("", "sans:example.test:443", (("invalid", "example.test:443"),)),
            ("", "sans:https://example.test", (("invalid", "https://example.test"),)),
        ):
            with self.subTest(allowed=allowed, cert=cert):
                references = mp.reference_names(allowed, cert)
                self.assertEqual(tuple((ref.kind, ref.reference or ref.original) for ref in references), expected)

    def test_native_san_name_selection_for_non_http_protocols(self):
        self.assertEqual(mp.native_reference_names("sans:*.test,Test_Name,[::1],[0:0:0:0:0:0:0:1]"),
                         ("test_name", "::1"))
        self.assertEqual(mp.native_reference_names("certificate.pem"), ())

    def test_service_root_symlink_cannot_escape_to_updater_root(self):
        with tempfile.TemporaryDirectory() as work:
            path = Path(work)
            (path / "a").write_text("service view")
            (path / "link").symlink_to("/a")
            root = os.open(path, os.O_PATH)
            try:
                with os.fdopen(mp.open_in_root(root, "/link", os.O_RDONLY)) as file:
                    self.assertEqual(file.read(), "service view")
            finally:
                os.close(root)

    def test_duplicate_interspersed_options_use_last_native_value(self):
        settings = mp.effective_settings(
            ["mailpit", "--listen=:70", "positional", "-l", ":82",
             "--smtp-require-tls=TRUE", "--smtp-require-tls=f"],
            {"MP_UI_BIND_ADDR": ":80"},
        )
        self.assertEqual(settings["listen"], ":82")
        self.assertFalse(settings["smtp-require-tls"])

    def test_invalid_cli_and_webroot_fail_admission(self):
        for argv in (["--unknown=1"], ["--smtp"], ["--smtp-require-starttls=yes"], ["-z"]):
            with self.subTest(argv=argv), self.assertRaises(mp.Inconclusive):
                mp.effective_settings(["mailpit", *argv], {})
        with self.assertRaises(mp.Inconclusive):
            mp.ready_path("prefix?query")
        with self.assertRaises(mp.Inconclusive):
            mp.parse_bind("::1:80")


class ProcessTests(unittest.TestCase):
    def setUp(self):
        work = tempfile.TemporaryDirectory(prefix="mailpit-proc.")
        self.addCleanup(work.cleanup)
        self.work = Path(work.name)
        self.proc = self.work / "100"
        self.proc.mkdir()
        self.root = self.work / "root"
        self.cwd = self.root / "working dir"
        self.cwd.mkdir(parents=True)
        (self.cwd / "file").write_bytes(b"working directory")
        (self.proc / "root").symlink_to(self.root)
        (self.proc / "cwd").symlink_to(self.cwd)
        (self.proc / "ns").mkdir()
        for name, tag in (("net", "net:[101]"), ("mnt", "mnt:[501]")):
            (self.proc / "ns" / tag).touch()
            (self.proc / "ns" / name).symlink_to(tag)
        (self.proc / "fd").mkdir()
        (self.proc / "net").mkdir()
        (self.proc / "status").write_text("Uid:\t135\t136\t137\t138\n")
        self.write_start(500)
        self.invocation = "0123456789abcdef0123456789abcdef"
        (self.proc / "environ").write_bytes(f"INVOCATION_ID={self.invocation}\0TMPDIR=dir with spaces\0".encode())
        (self.proc / "cmdline").write_bytes(b"app\0--database=path with spaces\0")
        with mock.patch.object(mp, "Path", return_value=self.work):
            self.process = mp.Process(100, self.invocation)

    def write_start(self, ticks):
        (self.proc / "stat").write_text("100 (service ) name) S " + "0 " * 18 + f"{ticks} 0\n")

    def test_context_keeps_initial_values_and_daemon_relative_paths(self):
        proc = self.process
        self.assertEqual(proc.env["TMPDIR"], "dir with spaces")
        self.assertEqual(proc.argv, ["app", "--database=path with spaces"])
        self.assertEqual(proc.uid, 136)
        self.assertEqual(proc.start, 500)
        self.assertEqual(proc.cwd, "/working dir")
        self.assertEqual(proc.fs_path("../working dir/file"), "/working dir/../working dir/file")
        for path in ("file", "../working dir/file"):
            with os.fdopen(proc.open_path(path, os.O_RDONLY), "rb") as stream:
                self.assertEqual(stream.read(), b"working directory")
        proc.stable()

    def test_inconclusive_invocation_and_disappearing_process(self):
        with mock.patch.object(mp, "Path", return_value=self.work):
            with self.assertRaises(mp.Inconclusive):
                mp.Process(100, "other")
            (self.proc / "cmdline").write_bytes(b"")
            with self.assertRaises(mp.NotReady):
                mp.Process(100, self.invocation)
        (self.proc / "stat").unlink()
        with self.assertRaises(FileNotFoundError):
            self.process.stable()

    def test_pid_reuse_and_mount_root_or_namespace_change_are_not_ready(self):
        self.write_start(501)
        with self.assertRaises(mp.NotReady):
            self.process.stable()
        self.write_start(500)
        for path in ("ns/net", "ns/mnt", "root", "cwd"):
            link = self.proc / path
            original = os.readlink(link)
            link.unlink()
            link.symlink_to(self.proc)
            with self.subTest(path=path), self.assertRaises(mp.NotReady):
                self.process.stable()
            link.unlink()
            link.symlink_to(original)
        self.process.stable()

    def test_network_entry_requires_native_success_and_identity_readback(self):
        libc = mock.Mock()
        with mock.patch.object(mp.ctypes, "CDLL", return_value=libc):
            with mock.patch.object(mp.os, "readlink", return_value=self.process.net):
                self.process.enter_network()
                libc.setns.assert_not_called()
            with mock.patch.object(mp.os, "readlink", side_effect=["net:[100]", self.process.net]):
                libc.setns.return_value = 0
                self.process.enter_network()
                libc.setns.assert_called_once()
            with mock.patch.object(mp.os, "readlink", return_value="net:[100]"):
                with self.assertRaises(mp.NotReady):
                    self.process.enter_network()
                libc.setns.return_value = -1
                with self.assertRaises(mp.Inconclusive):
                    self.process.enter_network()

    def test_fd_disappearance_and_socket_table(self):
        (self.proc / "fd/1").symlink_to("socket:[77]")
        (self.proc / "fd/2").symlink_to("file")
        (self.proc / "fd/3").touch()
        readlink = os.readlink

        def model(path):
            if path.name == "3":
                raise FileNotFoundError(path)
            return readlink(path)

        with mock.patch.object(mp.os, "readlink", side_effect=model):
            self.assertEqual(self.process.socket_inodes(), {77})
        (self.proc / "net/tcp").write_text(
            "header\n0: 0100007F:1234 00000000:0000 0A 0 0 0 0 0 77\n"
        )
        self.assertEqual(list(self.process.tcp_rows()), [(("127.0.0.1", 4660), ("0.0.0.0", 0), "0A", 77)])


class SocketTests(unittest.TestCase):
    def test_owned_hostname_and_ephemeral_port_candidates(self):
        proc = mock.Mock()
        proc.socket_inodes.return_value = {19, 20, 21, 23}
        proc.tcp_rows.return_value = [
            (("0.0.0.0", 8010), ("0.0.0.0", 0), "0A", 19),
            (("::", 8011), ("::", 0), "0A", 20),
            (("fe80::1", 8012), ("::", 0), "0A", 21),
            (("127.0.0.1", 8013), ("0.0.0.0", 0), "0A", 22),
            (("127.0.0.1", 8014), ("127.0.0.1", 60000), "01", 23),
        ]
        self.assertEqual(mp.tcp_candidates(proc, ("mail.example.test", 8010)), [("127.0.0.1", 8010, 19)])
        self.assertEqual(mp.tcp_candidates(proc, ("::", 8011)), [("::1", 8011, 20), ("127.0.0.1", 8011, 20)])
        self.assertEqual(mp.tcp_candidates(proc, ("fe80::1%eth0", 0)), [("fe80::1%eth0", 8012, 21)])
        self.assertEqual(mp.tcp_candidates(proc, ("", 8010)), [("127.0.0.1", 8010, 19)])
        self.assertEqual(mp.tcp_candidates(proc, ("0.0.0.0", 8011)),
                         [("127.0.0.1", 8011, 20), ("::1", 8011, 20)])
        self.assertFalse(mp.tcp_candidates(proc, ("127.0.0.1", 8013)))  # foreign inode
        proc.socket_inodes.return_value.add(22)
        self.assertEqual(mp.tcp_candidates(proc, ("127.0.0.1", 8013)), [("127.0.0.1", 8013, 22)])
        self.assertEqual(mp.tcp_candidates(proc, ("::ffff:127.0.0.1", 8013)), [("127.0.0.1", 8013, 22)])
        self.assertFalse(mp.tcp_candidates(proc, ("127.0.0.1", 8010)))
        self.assertFalse(mp.tcp_candidates(proc, ("", 8013)))
        self.assertFalse(mp.tcp_candidates(proc, ("0.0.0.0", 8013)))
        self.assertFalse(mp.tcp_candidates(proc, ("::", 8013)))
        self.assertFalse(mp.tcp_candidates(proc, ("127.0.0.1", 8014)))

    def test_tcp_tuple_and_actual_peer_inode(self):
        sock = mock.Mock()
        sock.getsockname.return_value = ("127.0.0.1", 39551)
        sock.getpeername.return_value = ("127.0.0.1", 2525)
        proc = mock.Mock()
        proc.tcp_rows.return_value = [(("127.0.0.1", 2525), ("127.0.0.1", 39551), "01", 725)]
        with mock.patch.object(mp.socket, "create_connection", return_value=sock):
            proc.socket_inodes.return_value = {725}
            self.assertIs(mp.connect_tcp(proc, ("127.0.0.1", 2525, 1)), sock)
            sock.close.assert_not_called()
            proc.socket_inodes.return_value = {726}
            with mock.patch.object(mp.time, "monotonic", side_effect=[0, 1]):
                with self.assertRaises(mp.NotReady):
                    mp.connect_tcp(proc, ("127.0.0.1", 2525, 1))
            sock.close.assert_called_once()

    def test_candidate_failures_try_siblings_and_preserve_terminal_error(self):
        targets = [("127.0.0.1", 8010, 19), ("127.0.0.2", 8010, 20)]
        sockets = [mock.MagicMock(), mock.MagicMock()]
        bind = ("host.example.test", 8010)
        terminal = ssl.SSLCertVerificationError("certificate name failure")
        with (mock.patch.object(mp, "tcp_candidates", return_value=targets),
              mock.patch.object(mp, "connect_tcp", side_effect=sockets)):
            probe = mock.Mock(side_effect=[terminal, None])
            self.assertEqual(mp.probe_listener(None, bind, (probe,), set()), 20)
        with (mock.patch.object(mp, "tcp_candidates", return_value=targets),
              mock.patch.object(mp, "connect_tcp", side_effect=sockets),
              self.assertRaises(ssl.SSLCertVerificationError) as caught):
            probe = mock.Mock(side_effect=[terminal, mp.NotReady()])
            mp.probe_listener(None, bind, (probe,), set())
        self.assertIs(caught.exception, terminal)
        with (mock.patch.object(mp, "tcp_candidates", side_effect=[targets, []]),
              mock.patch.object(mp, "connect_tcp", return_value=sockets[0]),
              self.assertRaisesRegex(mp.NotReady, "listener changed")):
            mp.probe_listener(None, bind, (mock.Mock(),), {20})

    def test_probe_exception_classification(self):
        wrong_role = ssl.SSLError()
        wrong_role.reason = "WRONG_VERSION_NUMBER"
        tls_failure = ssl.SSLError()
        tls_failure.reason = "NO_SHARED_CIPHER"
        for error, terminal in ((mp.NotReady(), False), (TimeoutError(), False),
                                (mp.http.client.BadStatusLine("+OK"), False), (wrong_role, False),
                                (ssl.SSLEOFError(), False), (tls_failure, True),
                                (ssl.SSLCertVerificationError(), True), (mp.Inconclusive(), True)):
            with self.subTest(error=error):
                self.assertIs(mp.terminal_probe_error(error), terminal)

    def test_unix_kernel_peer_and_non_socket_refusals(self):
        proc = LocalCertificateView()
        proc.pid = os.getpid()
        with tempfile.TemporaryDirectory(prefix="mp-unix.") as work, socket.socket(socket.AF_UNIX) as listener:
            path = str(Path(work) / "native socket")
            original = os.open(".", os.O_RDONLY | os.O_DIRECTORY)
            try:
                os.chdir(work)
                listener.bind("native socket")
            finally:
                os.fchdir(original)
                os.close(original)
            listener.listen()
            sock, identity = mp.connect_unix(proc, path)
            with sock:
                self.assertEqual(identity, (os.stat(path).st_dev, os.stat(path).st_ino))
            proc.pid += 1
            with self.assertRaises(mp.NotReady):
                mp.connect_unix(proc, path)
            with self.assertRaises(mp.NotReady):
                mp.connect_unix(proc, str(Path(work) / "absent"))
            with self.assertRaises(mp.Inconclusive):
                mp.connect_unix(proc, path=work)


def smtp_responder(sock, expect_eof=True):
    with sock.makefile("rb") as reader:
        sock.sendall(b"220 fixture ESMTP Mailpit\r\n")
        assert reader.readline() == b"EHLO localhost\r\n"
        sock.sendall(b"250-fixture\r\n250 SIZE 123\r\n")
        assert reader.readline() == b"QUIT\r\n"
        sock.sendall(b"221 Bye\r\n")
        if expect_eof:
            assert reader.readline() == b""


def pop3_responder(sock):
    with sock.makefile("rb") as reader:
        sock.sendall(b"+OK Mailpit (fixture) POP3 server\r\n")
        assert reader.readline() == b"CAPA\r\n"
        sock.sendall(b"+OK capability list follows\r\nTOP\r\nUSER\r\nUIDL\r\nIMPLEMENTATION Mailpit\r\n.\r\n")
        assert reader.readline() == b"QUIT\r\n"
        sock.sendall(b"+OK goodbye\r\n")


def metrics_responder(sock):
    with sock.makefile("rb") as reader:
        request = reader.readline()
        if not request:
            return False  # POP3 candidate reads the greeting before sending anything.
        assert request == b"GET /metrics HTTP/1.1\r\n"
        for line in reader:
            if line == b"\r\n":
                break
        body = b"# TYPE mailpit_uptime_seconds gauge\nmailpit_uptime_seconds 5\n"
        sock.sendall(b"HTTP/1.1 200 OK\r\nContent-Type: text/plain; version=0.0.4; charset=utf-8\r\n"
                     + f"Content-Length: {len(body)}\r\n\r\n".encode() + body)
        return True


@contextlib.contextmanager
def ancillary_sockets(order, missing=None, pop3_server=None, pop3_cert=None):
    process = mp.Process.__new__(mp.Process)
    process.proc = Path("/proc/self")
    process.cwd = os.getcwd()
    process.env = {"MP_POP3_AUTH": "fixture-is-enabled"}
    real_rows = process.tcp_rows
    complete = set()
    errors = []
    stopping = threading.Event()
    with contextlib.ExitStack() as lifetime:
        port = 0
        listeners = {}
        for role, address in (("metrics", "127.0.0.1"), ("pop3", "127.0.0.2")):
            if role == missing:
                continue
            listener = lifetime.enter_context(socket.socket())
            listener.bind((address, port))
            port = listener.getsockname()[1]
            listener.listen()
            listener.settimeout(0.1)
            listeners[role] = listener
        metrics_first = order == "metrics"
        process.tcp_rows = lambda: sorted(real_rows(), key=lambda row: (row[0][0] == "127.0.0.1") != metrics_first)

        def serve(role, listener):
            while not stopping.is_set():
                try:
                    sock, _ = listener.accept()
                except TimeoutError:
                    continue
                try:
                    with sock:
                        sock.settimeout(2)
                        if role == "pop3":
                            if pop3_server:
                                with pop3_server.wrap_socket(sock, server_side=True) as stream:
                                    pop3_responder(stream)
                            else:
                                pop3_responder(sock)
                        elif not metrics_responder(sock):
                            continue
                    complete.add(role)
                except Exception as error:
                    errors.append(error)

        threads = [threading.Thread(target=serve, args=item) for item in listeners.items()]
        for thread in threads:
            thread.start()
        try:
            settings = mp.effective_settings(["mailpit", "--pop3=pop.example.test:" + str(port),
                                              "--enable-prometheus=127.0.0.1:" + str(port),
                                              "--pop3-tls-cert=" + str(pop3_cert or "")], {})
            yield process, settings, complete
        finally:
            stopping.set()
            for thread in threads:
                thread.join()
            if errors:
                raise errors[0]


class ProtocolTests(unittest.TestCase):
    def test_plaintext_protocol_ignores_supplied_tls_names(self):
        probe = mock.Mock()
        with mp.protocol_probes(None, "", ("mailpit_dev",), probe) as ((attempt,), tls):
            self.assertIsNone(tls)
            attempt(None)
        probe.assert_called_once_with(None, tls=None, name=None)

    def test_http_authority_formats_one_reference(self):
        for source, expected in (
            (None, (None, "localhost")),
            ("mailpit.example.test", ("mailpit.example.test", "mailpit.example.test")),
            ("mailpit_dev", ("mailpit_dev", "mailpit_dev")),
            ("b\u00fccher.example.test", ("xn--bcher-kva.example.test", "xn--bcher-kva.example.test")),
            ("127.0.0.1", ("127.0.0.1", "127.0.0.1")),
            ("127.0.0.1:0", ("127.0.0.1", "127.0.0.1")),
            ("0:0:0:0:0:0:0:1", ("::1", "[::1]")),
            ("[::1]", ("::1", "[::1]")),
            ("https://[fe80::1%eth0]:65535", ("fe80::1", "[fe80::1]")),
            (" \tHttp_Test:00443 ", ("http_test", "http_test")),
            ("http://Example.Test.:443", ("example.test", "example.test")),
            ("host%20.test", ("host%20.test", "host%20.test")),
        ):
            with self.subTest(source=source):
                result = mp.parse_http_reference(source) if source is not None else None
                if result is not None:
                    self.assertEqual(result, mp.HTTPReference("concrete", *expected))
                self.assertEqual(mp.http_authority(result), expected)

    def test_http_authority_refuses_unsafe_framing_and_idna_errors(self):
        for name in ("", "a b", "a\tb", "a\rb", "a\nb", "a\x00b", "a\x1fb", "a\x7fb",
                     "a/b", r"a\b", "a?b", "a#b", "a@b", "a\uff0fb", "a:b", "[a]",
                     "\u00ad", "\udcff", "\u00fc" * 64, "https://", "http://:443",
                     "example.test:", "example.test:65536", "example.test:-1", "example.test:\uff11",
                     "[::1]extra", "prefix[::1]", "[v1.example]", "[127.0.0.1]", "[::1",
                     "example.test\uff1a443", "\uff3b::1\uff3d", "fe80::1%zone:443",
                     "[fe80::1%zone*]:443", "\x1fexample.test"):
            with self.subTest(name=name):
                result = mp.parse_http_reference(name)
                self.assertEqual(result, mp.HTTPReference("invalid", original=name))
                with self.assertRaisesRegex(mp.Inconclusive, "^invalid HTTP TLS authority$"):
                    mp.http_authority(result)

    def test_http_reference_checks_raw_and_normalized_authority_framing(self):
        for raw, normalized in (("/", "\uff0f"), ("\\", "\uff3c"), ("?", "\uff1f"),
                                ("#", "\uff03"), ("@", "\uff20"), (" ", "\u3000")):
            for delimiter in (raw, normalized):
                for name in (f"a{delimiter}b", f"a:4{delimiter}43", f"[::1]:443{delimiter}suffix"):
                    with self.subTest(name=name):
                        self.assertEqual(mp.parse_http_reference(name), mp.HTTPReference("invalid", original=name))

    def test_http_reference_checks_authority_before_classifying_wildcard(self):
        for name in ("*", "*.test", "https://*.test:443"):
            with self.subTest(name=name):
                result = mp.parse_http_reference(name)
                self.assertEqual(result, mp.HTTPReference("wildcard"))
                with self.assertRaisesRegex(mp.Inconclusive, "^invalid HTTP TLS authority$"):
                    mp.http_authority(result)
        for name in ("a:*", "a/*", "*@a", "[::1]*", "a:443\uff0f*", "*\udcff"):
            with self.subTest(name=name):
                self.assertEqual(mp.parse_http_reference(name), mp.HTTPReference("invalid", original=name))

    def test_http_reference_is_immutable(self):
        result = mp.parse_http_reference("example.test")
        with self.assertRaises(AttributeError):
            result.kind = "wildcard"

    def test_http_reference_host_only_mode_preserves_native_sans(self):
        for token, expected in (
            ("Test_Name.", mp.HTTPReference("concrete", "test_name", "test_name")),
            ("[::1]", mp.HTTPReference("concrete", "::1", "[::1]")),
            ("::1", mp.HTTPReference("concrete", "::1", "[::1]")),
            ("*.test", mp.HTTPReference("wildcard")),
            ("host:443", mp.HTTPReference("invalid", original="host:443")),
            ("https://host", mp.HTTPReference("invalid", original="https://host")),
            ("*.test/path", mp.HTTPReference("invalid", original="*.test/path")),
        ):
            with self.subTest(token=token):
                self.assertEqual(mp.parse_http_reference(token, host_only=True), expected)

    def test_invalid_http_alternative_does_not_start_transport(self):
        for name in ("example.test:invalid", "example.test/path"):
            with self.subTest(name=name), self.assertRaisesRegex(mp.Inconclusive, "^invalid HTTP TLS authority$"):
                unused = mock.Mock()
                try:
                    mp.http_probe(unused, unused, mp.parse_http_reference(name), "/readyz")
                finally:
                    self.assertEqual(unused.mock_calls, [])

    def test_same_port_ancillary_roles_complete_in_both_orders(self):
        for order in ("pop3", "metrics"):
            with self.subTest(first=order):
                excluded = set()
                with ancillary_sockets(order) as (process, settings, complete):
                    mp.verify_ancillary(process, settings, excluded)
                self.assertEqual(complete, {"pop3", "metrics"})
                self.assertEqual(len(excluded), 2)

    def test_each_configured_ancillary_role_is_required(self):
        for role in ("pop3", "metrics"):
            with self.subTest(missing=role), ancillary_sockets("metrics", role) as (process, settings, _):
                with self.assertRaises(mp.NotReady):
                    mp.verify_ancillary(process, settings, set())

    def test_pop3_requires_mailpit_capability_before_quit(self):
        def wrong_implementation(sock):
            with sock.makefile("rb") as reader:
                sock.sendall(b"+OK Mailpit POP3 server\r\n")
                self.assertEqual(reader.readline(), b"CAPA\r\n")
                sock.sendall(b"+OK capability list follows\r\nIMPLEMENTATION Other\r\n.\r\n")
                self.assertEqual(reader.readline(), b"")

        with exchange(wrong_implementation) as sock, self.assertRaisesRegex(mp.NotReady, "CAPA"):
            mp.probe_pop3(sock, None, None)

    def test_metrics_checks_status_type_and_streamed_sample(self):
        cases = ((200, b"text/plain; version=0.0.4; charset=utf-8", b"mailpit_uptime_seconds 5\n", True),
                 (404, b"text/plain; version=0.0.4; charset=utf-8", b"mailpit_uptime_seconds 5\n", False),
                 (200, b"text/html", b"mailpit_uptime_seconds 5\n", False),
                 (200, b"text/plain; version=0.0.4; charset=utf-8", b"other_uptime_seconds 5\n", False))
        for status, content_type, sample, ready in cases:
            def serve(sock):
                with sock.makefile("rb") as reader:
                    assert reader.readline() == b"GET /metrics HTTP/1.1\r\n"
                    for line in reader:
                        if line == b"\r\n":
                            break
                    body = b"# TYPE unrelated gauge\n" * 1024 + sample
                    chunks = b"".join(f"{len(piece):x}\r\n".encode() + piece + b"\r\n"
                                      for piece in (body[:5], body[5:-3], body[-3:]))
                    sock.sendall(f"HTTP/1.1 {status} status\r\n".encode() + b"Content-Type: " + content_type
                                 + b"\r\nTransfer-Encoding: chunked\r\n\r\n" + chunks + b"0\r\n\r\n")

            with self.subTest(status=status, type=content_type, sample=sample), exchange(serve) as sock:
                if ready:
                    mp.probe_metrics(sock)
                else:
                    with self.assertRaises(mp.NotReady):
                        mp.probe_metrics(sock)

    def test_smtp_ehlo_quit_only(self):
        with exchange(smtp_responder) as client:
            mp.probe_smtp(client, None, None, False)

    def test_smtp_multiline_requires_matching_status(self):
        lines = iter([b"250-extension\r\n", b"221 incorrect\r\n"])
        with self.assertRaises(mp.NotReady):
            mp.smtp_reply(lambda _: next(lines), 250)

    def test_smtp_valid_response_can_exceed_64_lines(self):
        lines = iter([b"250-extension\r\n"] * 70 + [b"250 ready\r\n"])
        self.assertEqual(mp.smtp_reply(lambda _: next(lines), 250), [b"EXTENSION"] * 70 + [b"READY"])

    def test_smtp_timeout(self):
        server, client = socket.socketpair()
        with server, client:
            client.settimeout(0.05)
            with self.assertRaises(TimeoutError):
                mp.probe_smtp(client, None, None, False)

    def test_http_exact_status_and_empty_body(self):
        for status, body, ready in [(200, b"", True), (200, b"fake", False),
                                    (503, b"busy", False), (302, b"", False)]:
            def serve(sock):
                with sock.makefile("rb") as reader:
                    assert reader.readline() == b"GET /mail/readyz HTTP/1.1\r\n"
                    while reader.readline() != b"\r\n":
                        pass
                    sock.sendall(f"HTTP/1.1 {status} x\r\nContent-Length: {len(body)}\r\n"
                                 "Connection: close\r\n\r\n".encode() + body)

            with self.subTest(status=status, body=body), exchange(serve) as sock:
                if ready:
                    mp.probe_http(sock, "/mail/readyz", "localhost")
                else:
                    with self.assertRaises(mp.NotReady):
                        mp.probe_http(sock, "/mail/readyz", "localhost")


class LocalCertificateView:
    env = {"SSL_CERT_FILE": "", "SSL_CERT_DIR": ""}

    def fs_path(self, path):
        return os.fspath(path)

    def open_path(self, path, flags):
        return os.open(path, flags)


class TLSTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        workspace = tempfile.TemporaryDirectory(prefix="mailpit-tls-test.")
        cls.addClassCleanup(workspace.cleanup)
        cls.work = Path(workspace.name)
        cls.openssl("req", "-new", "-x509", "-newkey", "ec", "-pkeyopt",
                    "ec_paramgen_curve:prime256v1", "-noenc", "-keyout", "ca.key",
                    "-out", "ca.pem", "-subj", "/CN=Fixture CA", "-days", "1",
                    "-addext", "basicConstraints=critical,CA:TRUE",
                    "-addext", "keyUsage=critical,keyCertSign,cRLSign")
        for leaf in ("server", "other", "client", "expired", "mailpit", "underscore", "idna"):
            usage = "clientAuth" if leaf == "client" else "serverAuth"
            san = {
                "mailpit": "DNS:mailpit.example.test,IP:127.0.0.1",
                "underscore": "DNS:mailpit_dev",
                "idna": "DNS:xn--bcher-kva.example.test",
            }.get(leaf, "DNS:*.example.test")
            (cls.work / (leaf + ".ext")).write_text(
                f"basicConstraints=CA:FALSE\nkeyUsage=digitalSignature\nextendedKeyUsage={usage}\n"
                f"subjectAltName={san}\nauthorityKeyIdentifier=keyid:always\n"
            )
            cls.openssl("req", "-new", "-newkey", "ec", "-pkeyopt",
                        "ec_paramgen_curve:prime256v1", "-noenc", "-keyout", leaf + ".key",
                        "-out", leaf + ".csr", "-subj", "/CN=*.example.test")
            validity = ("-not_before", "20000101000000Z", "-not_after", "20010101000000Z")
            cls.openssl("x509", "-req", "-in", leaf + ".csr", "-CA", "ca.pem",
                        "-CAkey", "ca.key", "-extfile", leaf + ".ext", "-out", leaf + ".pem",
                        *(validity if leaf == "expired" else ("-days", "1")))
        (cls.work / "intermediate.ext").write_text(
            "basicConstraints=critical,CA:TRUE,pathlen:0\nkeyUsage=critical,keyCertSign,cRLSign\n"
            "subjectKeyIdentifier=hash\nauthorityKeyIdentifier=keyid:always\n"
        )
        cls.openssl("req", "-new", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
                    "-noenc", "-keyout", "intermediate.key", "-out", "intermediate.csr",
                    "-subj", "/CN=Fixture intermediate")
        cls.openssl("x509", "-req", "-in", "intermediate.csr", "-CA", "ca.pem", "-CAkey", "ca.key",
                    "-extfile", "intermediate.ext", "-out", "intermediate.pem", "-days", "1")
        cls.openssl("x509", "-req", "-in", "server.csr", "-CA", "intermediate.pem", "-CAkey", "intermediate.key",
                    "-extfile", "server.ext", "-out", "chained-leaf.pem", "-days", "1")
        (cls.work / "chain.pem").write_bytes((cls.work / "chained-leaf.pem").read_bytes()
                                             + (cls.work / "intermediate.pem").read_bytes()
                                             + (cls.work / "ca.pem").read_bytes())
        cls.openssl("x509", "-in", "ca.pem", "-addreject", "serverAuth", "-trustout", "-out", "rejected-ca.pem")
        cls.openssl("req", "-new", "-newkey", "rsa:2048", "-noenc", "-keyout", "native.key",
                    "-out", "native.csr", "-subj", "/O=Mailpit self-signed certificate/CN=mail.example.test")
        for cert, usage in (("native", "serverAuth,clientAuth"), ("self-client", "clientAuth"),
                            ("self-expired", "serverAuth")):
            (cls.work / "self.ext").write_text(
                "basicConstraints=critical,CA:FALSE\n"
                "keyUsage=critical,digitalSignature,keyEncipherment,dataEncipherment,keyAgreement\n"
                f"extendedKeyUsage={usage}\nsubjectAltName=DNS:mail.example.test\n"
                "subjectKeyIdentifier=none\nauthorityKeyIdentifier=none\n"
            )
            cls.openssl("x509", "-req", "-in", "native.csr", "-signkey", "native.key", "-extfile", "self.ext",
                        "-out", cert + ".pem", *(validity if cert == "self-expired" else ("-days", "1")))
        cls.openssl("x509", "-in", "native.pem", "-badsig", "-out", "self-badsig.pem")

    @classmethod
    def openssl(cls, *args):
        subprocess.run(["openssl", *args], cwd=cls.work, check=True, capture_output=True, timeout=5)

    def server_context(self, leaf, key=None):
        server = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        server.load_cert_chain(self.work / (leaf + ".pem"), self.work / ((key or leaf) + ".key"))
        return server

    def handshake(self, wrap, leaf, *, key=None, code=None):
        server = self.server_context(leaf, key=key)

        def respond(sock):
            if code is None:
                with server.wrap_socket(sock, server_side=True):
                    pass
            else:
                with self.assertRaises(ssl.SSLError):
                    server.wrap_socket(sock, server_side=True)

        with exchange(respond) as sock:
            if code is None:
                with wrap(sock):
                    pass
            else:
                with self.assertRaises(ssl.SSLCertVerificationError) as caught:
                    wrap(sock)
                self.assertEqual(caught.exception.verify_code, code)

    @contextlib.contextmanager
    def owned_listener(self, responder, unix=None):
        family = socket.AF_UNIX if unix else socket.AF_INET
        with socket.socket(family) as listener:
            if unix:
                original = os.open(".", os.O_RDONLY | os.O_DIRECTORY)
                try:
                    os.chdir(unix.parent)
                    listener.bind(unix.name)
                finally:
                    os.fchdir(original)
                    os.close(original)
            else:
                listener.bind(("127.0.0.1", 0))
            listener.listen()
            listener.settimeout(0.1)
            stopping = threading.Event()
            errors, peers = [], []

            def serve():
                while not stopping.is_set():
                    try:
                        sock, peer = listener.accept()
                    except TimeoutError:
                        continue
                    try:
                        with sock:
                            sock.settimeout(2)
                            peers.append(peer)
                            responder(sock)
                    except Exception as error:
                        errors.append(error)

            thread = threading.Thread(target=serve)
            thread.start()
            try:
                yield listener.getsockname(), peers
            finally:
                stopping.set()
                thread.join()
                if errors:
                    raise errors[0]

    def owned_process(self, http, smtp, allowed, certificate=""):
        process = mp.Process.__new__(mp.Process)
        process.proc = Path("/proc/self")
        process.cwd = os.getcwd()
        process.start = 0
        process.uid = os.getuid()
        process.enter_network = mock.Mock()
        process.stable = mock.Mock()
        process.argv = ["mailpit", f"--listen=127.0.0.1:{http[1]}", f"--smtp=127.0.0.1:{smtp[1]}",
                        f"--allowed-hosts={allowed}", f"--ui-tls-cert={certificate}"]
        process.env = {"SSL_CERT_FILE": str(self.work / "ca.pem"), "SSL_CERT_DIR": "", "TMPDIR": str(self.work)}
        return process

    def http_ready_response(self, sock, requests):
        with sock.makefile("rb") as reader:
            self.assertEqual(reader.readline(), b"GET /readyz HTTP/1.1\r\n")
            requests.append(reader.readline())
            self.assertEqual(reader.readline(), b"Connection: close\r\n")
            self.assertEqual(reader.readline(), b"\r\n")
            sock.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n")

    def test_check_process_plaintext_http_ignores_host_allowlist(self):
        for allowed in ("mailpit_dev", "bad/reference,mailpit_dev,\u00fc.example,broken\r\nheader"):
            with self.subTest(allowed=allowed):
                requests = []
                with (self.owned_listener(partial(self.http_ready_response, requests=requests)) as (http, _),
                      self.owned_listener(smtp_responder) as (smtp, smtp_peers)):
                    process = self.owned_process(http, smtp, allowed)
                    with (mock.patch.object(mp, "reference_names", wraps=mp.reference_names) as references,
                          mock.patch.object(mp, "TLSProbe", side_effect=AssertionError("unexpected TLS probe"))):
                        self.assertEqual(mp.check_process(process), "Mailpit HTTP/DB and SMTP verified")
                    references.assert_not_called()
                    process.stable.assert_called_once_with()
                self.assertEqual(requests, [b"Host: localhost\r\n"])
                self.assertEqual(len(smtp_peers), 1)

    def assert_named_http_attempts(self, certificate, cases, configured=None):
        server = self.server_context(certificate)
        requests = []

        def respond(sock):
            if not sock.recv(1, socket.MSG_PEEK):
                return  # An invalid reference must send neither TLS nor HTTP bytes.
            try:
                stream = server.wrap_socket(sock, server_side=True)
            except ssl.SSLError as error:
                self.assertEqual(error.reason, "SSLV3_ALERT_BAD_CERTIFICATE")
                return
            with stream:
                self.http_ready_response(stream, requests)

        for allowed, host, connections in cases:
            with self.subTest(allowed=allowed):
                requests.clear()
                with self.owned_listener(respond) as (http, peers), self.owned_listener(smtp_responder) as (smtp, smtp_peers):
                    process = self.owned_process(http, smtp, allowed, configured or self.work / (certificate + ".pem"))
                    output, diagnostics = io.StringIO(), io.StringIO()
                    with (mock.patch.object(mp, "Process", return_value=process),
                          mock.patch.object(mp.sys, "argv", ["checker", str(os.getpid()), "fixture"]),
                          contextlib.redirect_stdout(output), contextlib.redirect_stderr(diagnostics)):
                        status = mp.main()
                self.assertEqual(status, 0 if host else 65, diagnostics.getvalue())
                self.assertEqual((len(peers), len(set(peers))), (connections, connections))
                self.assertEqual(requests, [f"Host: {host}\r\n".encode()] if host else [])
                self.assertEqual(output.getvalue(), "Mailpit HTTP/DB and SMTP verified (TLS: hostname)\n" if host else "")
                if host:
                    self.assertEqual(diagnostics.getvalue(), "")
                self.assertEqual(len(smtp_peers), int(host is not None))
                self.assertEqual(process.stable.call_count, int(host is not None))

    def test_http_tries_each_authoritative_name_on_a_fresh_owned_socket(self):
        public = self.work / ".mailpit-100-public.pem"
        public.write_bytes((self.work / "mailpit.pem").read_bytes())
        public.chmod(0o600)
        self.addCleanup(public.unlink)
        self.assert_named_http_attempts("mailpit", (
            ("localhost,mailpit.example.test", "mailpit.example.test", 2),
            ("mailpit.example.test,localhost", "mailpit.example.test", 1),
            ("LOCALHOST,localhost,127.0.0.1", "127.0.0.1", 2),
            ("localhost,wrong.invalid", None, 2),
        ), configured="sans:mailpit.example.test,127.0.0.1")

    def test_http_underscore_is_an_ordinary_tls_alternative(self):
        self.assert_named_http_attempts("mailpit", (
            ("mailpit_dev,mailpit.example.test", "mailpit.example.test", 2),
            ("mailpit.example.test,mailpit_dev", "mailpit.example.test", 1),
        ))
        self.assert_named_http_attempts("underscore", (("mailpit_dev", "mailpit_dev", 1),))

    def test_http_idna_reference_matches_the_sent_host(self):
        self.assert_named_http_attempts("idna", (("B\u00dcCHER.example.test.", "xn--bcher-kva.example.test", 1),))

    def test_unusable_http_alternatives_neither_preempt_a_good_name_nor_allow_a_pin(self):
        public = self.work / ".mailpit-101-public.pem"
        public.write_bytes((self.work / "mailpit.pem").read_bytes())
        public.chmod(0o600)
        self.addCleanup(public.unlink)
        self.assert_named_http_attempts("mailpit", (
            ("bad/reference,mailpit.example.test", "mailpit.example.test", 2),
            ("mailpit.example.test,bad/reference", "mailpit.example.test", 1),
            ("bad/reference", None, 1),
            ("mailpit.example.test:/path", None, 1),
            ("mailpit.example.test\r\nheader", None, 1),
            ("\udcff,mailpit.example.test", "mailpit.example.test", 2),
            ("\udcff", None, 1),
        ), configured="sans:mailpit.example.test,127.0.0.1")

    def test_complete_authority_invalid_suffixes_remain_authoritative(self):
        public = self.work / ".mailpit-102-public.pem"
        public.write_bytes((self.work / "mailpit.pem").read_bytes())
        public.chmod(0o600)
        self.addCleanup(public.unlink)
        invalid = (
            "mailpit.example.test:443\uff0fpath",
            "mailpit.example.test:bad/*",
            "mailpit.example.test:*",
            "mailpit.example.test/*",
            "*@mailpit.example.test",
            "[::1]*",
            "mailpit.example.test:443\uff0f*",
            "mailpit.example.test\uff1a443*",
            "https://",
            "mailpit.example.test:65536",
        )
        for configured in (None, "sans:mailpit.example.test,127.0.0.1"):
            cases = []
            for name in invalid:
                cases.extend(((name, None, 1),
                              (name + ",mailpit.example.test", "mailpit.example.test", 2),
                              ("mailpit.example.test," + name, "mailpit.example.test", 1)))
            self.assert_named_http_attempts("mailpit", cases, configured=configured)

    def test_http_fallback_names_are_hosts_not_source_authorities(self):
        public = self.work / ".mailpit-103-public.pem"
        public.write_bytes((self.work / "mailpit.pem").read_bytes())
        public.chmod(0o600)
        self.addCleanup(public.unlink)
        # Keep real generated-certificate attribution, but supply each malformed
        # native SAN as its exact claimed source to exercise the selection owner.
        original = mp.generated_candidates

        def attributed_candidates(process, configured):
            return original(process, "sans:mailpit.example.test,127.0.0.1")

        for name in ("*.test/path", "mailpit.example.test:*", "https://mailpit.example.test"):
            with self.subTest(name=name), mock.patch.object(
                    mp, "generated_candidates", side_effect=attributed_candidates):
                self.assert_named_http_attempts("mailpit", (("", None, 1),), configured="sans:" + name)

    def test_named_smtp_unix_and_pop3_tcp_retry_on_fresh_sockets(self):
        process = mp.Process.__new__(mp.Process)
        process.proc = Path("/proc/self")
        process.cwd = os.getcwd()
        process.pid = os.getpid()
        process.env = {"SSL_CERT_FILE": str(self.work / "ca.pem"), "SSL_CERT_DIR": ""}
        server = self.server_context("mailpit")
        for probe, native, unix, options in (
            (mp.probe_smtp, partial(smtp_responder, expect_eof=False), self.work / "smtp.sock", {"starttls": False}),
            (mp.probe_pop3, pop3_responder, None, {}),
        ):
            completed = []

            def respond(sock):
                try:
                    stream = server.wrap_socket(sock, server_side=True)
                except ssl.SSLError as error:
                    self.assertEqual(error.reason, "SSLV3_ALERT_BAD_CERTIFICATE")
                    return
                with stream:
                    native(stream)
                    completed.append(True)

            with self.subTest(protocol=probe.__name__):
                with (self.owned_listener(respond, unix) as (address, peers),
                      mp.protocol_probes(process, self.work / "mailpit.pem", ("localhost", "mailpit.example.test"),
                                         probe, **options) as (probes, tls)):
                    inode = mp.probe_listener(process, str(unix) if unix else address, probes, set())
                    tls.verify_files()
                self.assertEqual(len(peers), 2)
                self.assertEqual(completed, [True])
                if unix:
                    self.assertIsNone(inode)
                else:
                    self.assertGreater(inode, 0)

    @staticmethod
    def wrap_for_test(sock, tls, name):
        return tls.wrap(sock, name)

    @contextlib.contextmanager
    def configured_tls(self, process, path, name=None):
        with mp.protocol_probes(process, path, (name,) if name is not None else (),
                                self.wrap_for_test) as ((wrap,), tls):
            self.assertEqual(tls.context.verify_mode, ssl.CERT_REQUIRED)
            yield wrap, tls

    def tls_fixture(self, config="server", name=None, process=None):
        return self.configured_tls(process or LocalCertificateView(), self.work / (config + ".pem"), name)

    def test_wildcard_only_https_exact_pin(self):
        server = self.server_context("server")

        def respond(sock):
            with server.wrap_socket(sock, server_side=True) as stream, stream.makefile("rb") as reader:
                self.assertEqual(reader.readline(), b"GET /readyz HTTP/1.1\r\n")
                while reader.readline() != b"\r\n":
                    pass
                stream.sendall(b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\n\r\n")

        names = mp.reference_names("", "sans:*.example.test")
        self.assertEqual(names, ())
        with (mp.protocol_probes(LocalCertificateView(), self.work / "server.pem", names,
                                 mp.http_probe, path="/readyz") as ((probe,), tls), exchange(respond) as sock):
            with self.assertRaisesRegex(mp.Inconclusive, "trust mode disagree"):
                tls.wrap(sock, "mail.example.test")
            probe(sock)
            tls.verify_files()

    def test_wildcard_only_smtp_tls_and_starttls_pin(self):
        server = self.server_context("server")
        for starttls in (False, True):
            def respond(sock):
                if starttls:
                    with sock.makefile("rb") as reader:
                        sock.sendall(b"220 fixture ESMTP Mailpit\r\n")
                        self.assertEqual(reader.readline(), b"EHLO localhost\r\n")
                        sock.sendall(b"250-fixture\r\n250 STARTTLS\r\n")
                        self.assertEqual(reader.readline(), b"STARTTLS\r\n")
                        sock.sendall(b"220 Ready for TLS\r\n")
                with server.wrap_socket(sock, server_side=True) as stream, stream.makefile("rb") as reader:
                    if not starttls:
                        stream.sendall(b"220 fixture ESMTP Mailpit\r\n")
                    self.assertEqual(reader.readline(), b"EHLO localhost\r\n")
                    stream.sendall(b"250 fixture\r\n")
                    self.assertEqual(reader.readline(), b"QUIT\r\n")
                    stream.sendall(b"221 Bye\r\n")

            with (self.subTest(starttls=starttls), exchange(respond) as sock,
                  mp.protocol_probes(LocalCertificateView(), self.work / "server.pem", (),
                                     mp.probe_smtp, starttls=starttls) as ((probe,), _)):
                probe(sock)

    def test_pop3_implicit_tls_uses_exact_public_pin(self):
        with ancillary_sockets("pop3", pop3_server=self.server_context("server"),
                               pop3_cert=self.work / "server.pem") as (process, settings, complete):
            roles, modes = mp.verify_ancillary(process, settings, set())
        self.assertEqual(complete, {"pop3", "metrics"})
        self.assertEqual(roles, ["POP3", "Prometheus"])
        self.assertEqual(modes, ["local certificate pin"])

    def test_named_root_and_intermediate_trust(self):
        process = LocalCertificateView()
        process.env = {**process.env, "SSL_CERT_FILE": str(self.work / "ca.pem")}
        for configured, key in (("server", "server"), ("chain", "server")):
            with self.subTest(configured=configured), self.tls_fixture(configured, "mail.example.test", process) as (wrap, tls):
                self.assertEqual(mp.tls_mode(tls), "hostname")
                self.assertTrue(tls.context.verify_flags & ssl.VERIFY_X509_STRICT)
                self.assertTrue(tls.context.verify_flags & ssl.VERIFY_X509_TRUSTED_FIRST)
                self.assertFalse(tls.context.verify_flags & ssl.VERIFY_X509_PARTIAL_CHAIN)
                with self.assertRaisesRegex(mp.Inconclusive, "trust mode disagree"):
                    tls.wrap(None, None)
                self.handshake(wrap, configured, key=key)
                tls.verify_files()
        with self.tls_fixture("chain", "mail.example.test") as (wrap, _):
            self.handshake(wrap, "chain", key="server", code=19)

    def test_independently_trusted_but_different_leaf_is_refused(self):
        process = LocalCertificateView()
        process.env = {**process.env, "SSL_CERT_FILE": str(self.work / "ca.pem")}
        server = self.server_context("other")

        def respond(sock):
            with server.wrap_socket(sock, server_side=True):
                pass

        with self.tls_fixture(name="mail.example.test", process=process) as (wrap, _), exchange(respond) as sock:
            with self.assertRaisesRegex(mp.Inconclusive, "does not match peer"):
                wrap(sock)

    def test_explicit_and_generated_self_signed_anchors(self):
        with self.tls_fixture("native", "mail.example.test") as (wrap, tls):
            self.handshake(wrap, "native")
            tls.verify_files()
        with tempfile.TemporaryDirectory(prefix="mp-native-shape.") as temp:
            process = LocalCertificateView()
            process.env = {**process.env, "TMPDIR": temp}
            process.start = 0
            process.uid = os.getuid()
            public = Path(temp, ".mailpit-123-public.pem")
            public.write_bytes((self.work / "native.pem").read_bytes())
            public.chmod(0o600)
            with self.configured_tls(process, "sans:mail.example.test", "mail.example.test") as (wrap, tls):
                self.handshake(wrap, "native")
                tls.verify_files()

    def test_anchor_requires_self_signature_server_purpose_and_validity(self):
        for cert, anchor in (("native", True), ("self-badsig", False), ("self-expired", False),
                             ("self-client", False), ("server", False)):
            with self.subTest(cert=cert):
                self.assertIs(mp.is_self_signed_anchor((self.work / (cert + ".pem")).read_text()), anchor)

    def service_trust_root(self):
        workspace = tempfile.TemporaryDirectory(prefix="mp-ca-root.")
        self.addCleanup(workspace.cleanup)
        root = Path(workspace.name)
        proc = mp.Process.__new__(mp.Process)
        proc.proc = root / "proc-fixture"
        proc.proc.mkdir()
        (proc.proc / "root").symlink_to(root)
        proc.cwd = "/work"
        for path in ("work", "certs", "etc/hashes", "etc/elsewhere"):
            (root / path).mkdir(parents=True)
        (root / "certs" / "server.pem").write_bytes((self.work / "server.pem").read_bytes())
        (root / "certs" / "ca.pem").write_bytes((self.work / "ca.pem").read_bytes())
        (root / "etc" / "roots.pem").symlink_to("/certs/ca.pem")
        proc.env = {"SSL_CERT_FILE": "../etc/roots.pem", "SSL_CERT_DIR": ""}
        return root, proc

    def ca_hash(self):
        return subprocess.check_output(["openssl", "x509", "-in", self.work / "ca.pem", "-noout",
                                        "-subject_hash"], text=True, timeout=5).strip()

    def test_daemon_relative_ca_file_ignores_updater_environment(self):
        _, process = self.service_trust_root()
        with (mock.patch.dict(mp.os.environ, {"SSL_CERT_FILE": "/missing-updater-ca", "SSL_CERT_DIR": "/absent"}),
              self.configured_tls(process, "/certs/server.pem", "mail.example.test") as (wrap, tls)):
            self.handshake(wrap, "server")
            tls.verify_files()

    def split_kernel_and_native_paths(self):
        root, process = self.service_trust_root()
        for path in ("etc/trust/certs", "srv/keys/revision1", "srv/keys/certs"):
            (root / path).mkdir(parents=True)
        (root / "etc/trust/current").symlink_to("/srv/keys/revision1")
        (root / "etc/trust/relative").symlink_to("../../srv/keys/revision1")
        (root / "etc/trust/roots.pem").write_bytes((self.work / "native.pem").read_bytes())
        (root / "srv/keys/roots.pem").symlink_to("../../certs/ca.pem")
        (root / "srv/keys/server.pem").write_bytes((self.work / "other.pem").read_bytes())
        (root / "etc/trust/server.pem").symlink_to("/certs/server.pem")
        return root, process

    def test_ca_paths_follow_symlinks_before_resolving_dotdot(self):
        root, process = self.split_kernel_and_native_paths()
        entry = self.ca_hash() + ".0"
        (root / "srv/keys/certs" / entry).symlink_to("../../../certs/ca.pem")
        (root / "etc/trust/certs" / entry).symlink_to("../roots.pem")
        for file, directory in (
            ("/etc/trust/current/../roots.pem", ""),
            ("../etc/trust/relative/../roots.pem", ""),
            ("", "/etc/trust/current/../certs"),
            ("", "../etc/trust/relative/../certs"),
        ):
            process.env = {"SSL_CERT_FILE": file, "SSL_CERT_DIR": directory}
            with (self.subTest(file=file, directory=directory),
                  self.configured_tls(process, "/certs/server.pem", "mail.example.test") as (wrap, tls)):
                self.handshake(wrap, "server")
                tls.verify_files()

    def test_explicit_pem_and_unix_bind_keep_native_lexical_cleaning(self):
        root, process = self.split_kernel_and_native_paths()
        process.pid = os.getpid()
        original_cert = "../etc/trust/current/../server.pem"
        with self.configured_tls(process, original_cert) as (wrap, tls):
            self.handshake(wrap, "server")
            tls.verify_files()
        path = root / "etc/trust/smtp.sock"
        with self.owned_listener(smtp_responder, path):
            sock, identity = mp.connect_unix(process, mp.parse_bind("unix:../etc/trust/current/../smtp.sock:0600"))
            with sock:
                mp.probe_smtp(sock, None, None, False)
            info = path.stat()
            self.assertEqual(identity, (info.st_dev, info.st_ino))

    def test_daemon_hashed_lookup_is_lazy_and_preserves_names_and_collisions(self):
        root, process = self.service_trust_root()
        process.env = {"SSL_CERT_FILE": "/uninstalled-default.pem",
                       "SSL_CERT_DIR": "/absent:../etc/elsewhere::../etc/hashes"}
        hashed = root / "etc/hashes"
        (hashed / "ca.pem").symlink_to("../../certs/ca.pem")
        wrong_hash = "00000000" if self.ca_hash() != "00000000" else "11111111"
        (hashed / (wrong_hash + ".0")).symlink_to("/certs/ca.pem")
        (hashed / (self.ca_hash() + ".1")).symlink_to("../../certs/ca.pem")
        with self.configured_tls(process, "/certs/server.pem", "mail.example.test") as (wrap, tls):
            self.assertEqual(tls.context.cert_store_stats()["x509"], 0)
            self.handshake(wrap, "server", code=20)
        (root / "certs/unrelated.pem").write_bytes((self.work / "native.pem").read_bytes())
        (hashed / (self.ca_hash() + ".0")).symlink_to("/certs/unrelated.pem")
        for name, code in (("mail.example.test", None), ("wrong.invalid", 62)):
            with self.subTest(name=name), self.configured_tls(process, "/certs/server.pem", name) as (wrap, tls):
                self.assertEqual(tls.context.cert_store_stats()["x509"], 0)
                self.handshake(wrap, "server", code=code)
                tls.verify_files()

    def test_original_aux_trust_and_bundle_entries_survive_projection(self):
        root, process = self.service_trust_root()
        bundle = root / "certs/ca.pem"
        other = (self.work / "native.pem").read_bytes()
        bundle.write_bytes(other + (self.work / "ca.pem").read_bytes())
        with self.configured_tls(process, "/certs/server.pem", "mail.example.test") as (wrap, _):
            self.handshake(wrap, "server")
        bundle.write_bytes((self.work / "rejected-ca.pem").read_bytes())
        with self.configured_tls(process, "/certs/server.pem", "mail.example.test") as (wrap, _):
            self.handshake(wrap, "server", code=28)
        process.env = {"SSL_CERT_FILE": "", "SSL_CERT_DIR": "/etc/hashes"}
        (root / "etc/hashes" / (self.ca_hash() + ".0")).symlink_to("/certs/ca.pem")
        with self.configured_tls(process, "/certs/server.pem", "mail.example.test") as (wrap, _):
            self.handshake(wrap, "server", code=28)

    def test_trust_inputs_revalidate_and_clean_up_on_failure(self):
        root, process = self.service_trust_root()
        process.env["SSL_CERT_DIR"] = "/etc/hashes"
        link = root / "etc/hashes" / (self.ca_hash() + ".0")
        link.symlink_to("/certs/ca.pem")
        with self.assertRaisesRegex(mp.Inconclusive, "trust source changed"), mp.public_trust_view(process) as trust:
            view = Path(trust.directories[0])
            held = [fd for _, _, fd, _ in trust.sources if fd is not None]
            self.assertTrue((view / link.name).is_file())
            path = root / "certs/ca.pem"
            path.rename(path.with_suffix(".old"))
            path.write_bytes((self.work / "ca.pem").read_bytes())
            trust.verify_files()
        self.assertFalse(view.exists())
        for fd in held:
            with self.subTest(fd=fd), self.assertRaises(OSError):
                os.fstat(fd)

    def test_missing_defaults_and_nonregular_or_bad_ca_input(self):
        root, process = self.service_trust_root()
        defaults = ssl.get_default_verify_paths()._replace(openssl_capath="/absent", openssl_cafile="/etc/roots.pem")
        process.env = {}
        with (mock.patch.object(mp.ssl, "get_default_verify_paths", return_value=defaults),
              self.configured_tls(process, "/certs/server.pem", "mail.example.test") as (wrap, tls)):
            self.handshake(wrap, "server")
            tls.verify_files()
        process.env = {"SSL_CERT_FILE": "/certs/ca.pem", "SSL_CERT_DIR": ""}
        ca = root / "certs/ca.pem"
        ca.write_text("invalid CA evidence\n")
        with self.assertRaises(ssl.SSLError), self.configured_tls(process, "/certs/server.pem", "mail.example.test"):
            self.fail("bad CA bundle reached the TLS probe")
        ca.unlink()
        os.mkfifo(ca)
        with self.assertRaises(mp.Inconclusive), mp.public_trust_view(process):
            self.fail("nonregular CA evidence reached the trust view")

    def test_wrong_leaf_purpose_expiry_or_name_is_refused(self):
        process = LocalCertificateView()
        process.env = {**process.env, "SSL_CERT_FILE": str(self.work / "ca.pem")}
        for leaf, config, name, code in (("other", "server", None, 20), ("client", "client", None, 26),
                                         ("expired", "expired", None, 10),
                                         ("server", "server", "other.invalid", 62)):
            server = self.server_context(leaf)

            def respond(sock):
                with self.assertRaises(ssl.SSLError):
                    server.wrap_socket(sock, server_side=True)

            with (self.subTest(leaf=leaf, name=name), self.tls_fixture(config, name, process) as (wrap, _),
                  exchange(respond) as sock):
                with self.assertRaises(ssl.SSLCertVerificationError) as caught:
                    wrap(sock)
                self.assertEqual(caught.exception.verify_code, code)

    def test_wrong_private_key_does_not_start_tls(self):
        server = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        with self.assertRaises(ssl.SSLError):
            server.load_cert_chain(self.work / "server.pem", self.work / "other.key")

    def test_matching_named_leaf_does_not_supply_its_own_trust(self):
        server = self.server_context("server")

        def respond(sock):
            try:
                with server.wrap_socket(sock, server_side=True):
                    pass
            except ssl.SSLError:
                pass

        with self.tls_fixture(name="mail.example.test") as (wrap, _), exchange(respond) as sock:
            with self.assertRaises(ssl.SSLCertVerificationError) as caught:
                with wrap(sock):
                    pass
            self.assertEqual(caught.exception.verify_code, 20)

    def test_pin_fails_if_local_file_changes_or_is_missing(self):
        path = self.work / "configured.pem"
        path.write_bytes((self.work / "server.pem").read_bytes())
        with self.configured_tls(LocalCertificateView(), path) as (_, tls):
            path.write_bytes((self.work / "other.pem").read_bytes())
            with self.assertRaises(mp.Inconclusive):
                tls.verify_files()
        path.unlink()
        with self.assertRaises(FileNotFoundError), self.configured_tls(LocalCertificateView(), path):
            self.fail("missing certificate reached the TLS probe")

    def test_regular_public_inputs_and_file_replacement_during_read(self):
        other = self.work / "other.pem"
        good = self.work / "server.pem"
        alias = self.work / "alias.pem"
        alias.symlink_to(good)
        proc = LocalCertificateView()
        self.assertEqual(mp.public_certificate(proc, alias)[0], good.read_text())
        with mock.patch.object(mp.subprocess, "run") as run:
            with self.assertRaises(mp.Inconclusive):
                mp.public_certificate(proc, alias, generated=True)
            fifo = self.work / "fifo"
            os.mkfifo(fifo)
            with self.assertRaises(mp.Inconclusive):
                mp.public_certificate(proc, fifo)
            run.assert_not_called()
        real_open = proc.open_path
        with mock.patch.object(proc, "open_path", side_effect=[real_open(good, os.O_PATH), real_open(other, os.O_PATH)]):
            with self.assertRaises(mp.Inconclusive):
                mp.public_certificate(proc, good)

    def test_generated_certificate_provenance_and_native_sans(self):
        with tempfile.TemporaryDirectory(prefix="mp-generated.") as work:
            proc = LocalCertificateView()
            proc.env = {"TMPDIR": work}
            proc.start = 0
            proc.uid = os.getuid()
            public = Path(work) / ".mailpit-101-public.pem"
            private = Path(work) / ".mailpit-102-private.pem"
            public.write_bytes((self.work / "server.pem").read_bytes())
            public.chmod(0o600)
            private.symlink_to(public)
            candidates = mp.generated_candidates(proc, "sans:*.EXAMPLE.TEST")
            self.assertEqual(len(candidates), 1)
            self.assertEqual(Path(candidates[0][0]), public)
            self.assertEqual(mp.cert_sans(candidates[0][1]), (("DNS", "*.example.test"),))
            for mode, name in ((0o644, "*.example.test"), (0o600, "wrong.invalid")):
                public.chmod(mode)
                with self.subTest(mode=mode, name=name), self.assertRaises(mp.Inconclusive):
                    mp.generated_candidates(proc, f"sans:{name}")
            proc.start = int(time.clock_gettime(time.CLOCK_BOOTTIME) + 60) * os.sysconf("SC_CLK_TCK")
            with self.assertRaises(mp.Inconclusive):
                mp.generated_candidates(proc, "sans:*.example.test")


if __name__ == "__main__":
    unittest.main()
