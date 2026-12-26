"""Which suites run in the Proxmox VE guest on GitHub, in which job, and which do not.

    python3 -B tests/guest-suites/suites.py list <group>
    python3 -B tests/guest-suites/suites.py not-run

tests/ci reads the same tables, to say where the suites it skips do run.
"""
import sys

# One job each. Within a job the order counts: a suite can use what an earlier one left.
GROUPS = {
    # Need nothing but the guest.
    'guest': (
        ('workflow-ownership', 'fixture'),
        ('workflow-entrypoints', 'fixture'),
        ('nvidia-integration', 'fixture'),
        ('codeberg-release', 'fixture'),
        ('lxc-update-publication', 'native-fixture'),
        ('maintenance-cleanup', 'native-fixture'),
        ('maintenance-temp-root', 'native-fixture'),
        ('maintenance-service-systemd', 'native-unit'),
        ('maintenance-service-edge-native', 'native-unit'),
        ('maintenance-kosmozoo-current', 'fixture'),
        ('maintenance-template-lock', 'native-fixture'),
        ('maintenance-globnotes', 'python-syntax'),
        ('maintenance-globnotes', 'runtime-lock-only'),
        ('maintenance-globnotes', 'native-fixture'),
    ),
    # Need the files of inputs.py. The last one also makes a container.
    'inputs': (
        ('maintenance-app-compat', 'fixture'),
        ('maintenance-build-hooks', 'fixture'),
        ('maintenance-gpg-key', 'fixture'),
        ('maintenance-immich', 'fixture'),
        ('maintenance-node24-vite', 'fixture'),
        ('maintenance-paperless-format-source', 'fixture'),
        ('maintenance-receiver-portability', 'fixture'),
        ('maintenance-replacement-review', 'fixture'),
        ('maintenance-tubearchivist', 'native-unit'),
        ('maintenance-update-lock', 'native-fixture'),
        ('maintenance-webtrees', 'fixture'),
        ('maintenance-zigbee2mqtt', 'fixture'),
        ('maintenance-lazylibrarian-native', 'bundle'),
    ),
    # Need the website's build tools.
    'contribution': (
        ('contribution', 'contribution'),
        ('proxmox-mcp', 'native-unit'),
    ),
    # Make a plain Debian container each and use real releases in it. GitHub allows an
    # address 60 lookups an hour without a login, so the ones with many are kept apart.
    'runtime': (
        ('uv-project-version', 'live-runtime'),
        ('codeberg-release', 'live'),
        ('codeberg-release', 'bundle'),
        ('romm-player-serving', 'live-runtime'),
    ),
    'releases': (
        ('github-force-deploy', 'live-runtime'),
    ),
    'services': (
        ('maintenance-kosmozoo-native', 'live-runtime'),
        ('migration-dragonfly-native', 'live-runtime'),
    ),
    # Install an app with its own command.
    'apps': (
        ('calibre-web-automated', 'nested-install'),
        ('odysseus', 'nested-install'),
    ),
    # Look at an app that guest.sh installs first.
    'romm': (
        ('romm-live-verification', 'installed-probe'),
    ),
    'globnotes': (
        ('maintenance-globnotes-lxc', 'guard'),
        ('maintenance-globnotes-lxc', 'native-app'),
        ('globnotes-browser', 'installed-probe'),
    ),
}

DEPLOY_STEP = 'a step of deploy.yml runs it; here it would change the admitted source'
OLD_SUBJECT = 'compares with a hand-made copy of an old version, and is expected to fail on it'
NOT_RUN = {
    ('romm-player-serving', 'setup'): 'live-runtime runs it first, in the same container',
    ('maintenance-runtime-hooks', 'fixture'): 'tests/ci runs its members one by one',
    ('go-unit', 'contribution'): DEPLOY_STEP,
    ('go-ast', 'contribution'): DEPLOY_STEP,
    ('catalogue', 'contribution'): DEPLOY_STEP,
    ('logos', 'contribution'): DEPLOY_STEP,
    ('maintenance-globnotes', 'baseline'): OLD_SUBJECT,
    ('maintenance-template-lock', 'baseline'): OLD_SUBJECT,
    ('maintenance-template-lock', 'pty-baseline'): OLD_SUBJECT,
    ('maintenance-template-lock', 'review-baseline'): 'workflow-entrypoints runs it',
    ('maintenance-update-lock', 'baseline'): OLD_SUBJECT,
    ('maintenance-update-lock', 'review-baseline'): OLD_SUBJECT,
    ('maintenance-update-lock', 'ui-no-detach'): OLD_SUBJECT,
}


def in_guest():
    """The names of the suites that one of the jobs runs."""
    return {suite for group in GROUPS.values() for suite, _ in group}


def main(arguments):
    if arguments == ['not-run']:
        for (suite, mode), reason in NOT_RUN.items():
            print(f'Not run: {suite}/{mode} ({reason})')
    elif len(arguments) == 2 and arguments[0] == 'list' and arguments[1] in GROUPS:
        for suite, mode in GROUPS[arguments[1]]:
            print(suite, mode)
    else:
        raise SystemExit(f'usage: suites.py not-run | list {"|".join(GROUPS)}')


if __name__ == '__main__':
    main(sys.argv[1:])
