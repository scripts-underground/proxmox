#!/usr/bin/env python3
"""Private credential assertions: never put a field value in a diagnostic."""

from pathlib import Path
import re
import stat
import subprocess
import sys


class CredentialFieldError(ValueError):
    """Carries only a field name, never credential data."""


def read_credentials(path):
    data = path.read_bytes()
    lines = data.splitlines(keepends=True)
    for field in (b"Username", b"Password"):
        entries = [line for line in lines if line.startswith(field + b":")]
        if len(entries) != 1:
            raise CredentialFieldError(field.decode())
    if len(lines) != 3 or lines[0] != b"Restic REST Server credentials\n":
        raise CredentialFieldError("format")
    if lines[1] != b"Username: admin\n":
        raise CredentialFieldError("Username")
    if re.fullmatch(rb"Password: [0-9a-f]{48}\n", lines[2]) is None:
        raise CredentialFieldError("Password")
    return b"admin", lines[2][10:-1]


def private_file(path):
    info = path.lstat()
    if (not stat.S_ISREG(info.st_mode) or stat.S_IMODE(info.st_mode) != 0o600
            or info.st_uid != 0 or info.st_gid != 0 or info.st_nlink != 1):
        raise ValueError("metadata")


def generated_credentials(case):
    credentials = case / "root/rest-server.creds"
    private_file(credentials)
    username, password = read_credentials(credentials)
    expected = (b"Restic REST Server credentials\nUsername: admin\nPassword: "
                + (case / "entropy").read_bytes().rstrip(b"\n") + b"\n")
    if credentials.read_bytes() != expected:
        raise ValueError("format")
    return username.decode(), password


def native_authentication(case):
    username, password = generated_credentials(case)
    account = case / "opt/rest-server/data/.htpasswd"
    private_file(account)
    if re.fullmatch(rb"admin:\$2[aby]\$[0-9]{2}\$[./A-Za-z0-9]{53}\n", account.read_bytes()) is None:
        raise ValueError("bcrypt")
    for candidate, valid in ((password, True), (b"wrong-password", False)):
        result = subprocess.run(
            ["htpasswd", "-v", "-i", str(account), username],
            input=candidate + b"\n", capture_output=True, timeout=10, check=False,
        )
        if (valid and result.returncode != 0) or (not valid and result.returncode != 3):
            raise ValueError("authentication")


def no_secret_output(case):
    password = (case / "entropy").read_bytes().rstrip(b"\n")
    for name in ("output", "build.log", "errors.log", "auth-argv", "services",
                 "retry-output", "retry.log", "retry-errors.log", "fresh-retry-output",
                 "fresh-retry.log", "fresh-retry-errors.log", "started-consumer"):
        path = case / name
        if path.exists() and password in path.read_bytes():
            raise ValueError("secret output")


def credential_parser_cases(case):
    path = case / "parser-input"
    good = (b"Restic REST Server credentials\nUsername: admin\nPassword: "
            + (case / "entropy").read_bytes().rstrip(b"\n") + b"\n")
    bad = (
        good.replace(b"Username: admin\n", b""),
        good + b"Username: admin\n",
        good.replace(b"Username: admin", b"Username: operator"),
        good.replace(b"Password: ", b"Password:"),
        good + b"Password: duplicate\n",
        b"Restic REST Server credentials\nUsername: admin\n",
        good.replace(b"Password: ", b"Password: $(touch SHOULD-NOT-EXIST)"),
        good[:-1],
    )
    path.touch(mode=0o600, exist_ok=False)
    try:
        path.write_bytes(good)
        read_credentials(path)
        for value in bad:
            path.write_bytes(value)
            try:
                read_credentials(path)
            except ValueError as error:
                if str(error) not in ("Username", "Password", "format"):
                    raise ValueError("parser diagnostic") from None
            else:
                raise ValueError("parser admission")
    finally:
        path.unlink(missing_ok=True)


def main():
    case, action = Path(sys.argv[1]), sys.argv[2]
    try:
        if action == "account":
            native_authentication(case)
            credential_parser_cases(case)
        elif action == "credentials":
            generated_credentials(case)
        elif action != "privacy":
            raise ValueError("action")
        no_secret_output(case)
    except CredentialFieldError as error:
        print(f"credential field: {error}")
        return 1
    except (OSError, ValueError, subprocess.SubprocessError):
        print("private credential check failed")
        return 1
    print("valid")
    return 0


if __name__ == "__main__":
    sys.exit(main())
