"""Preservation document checks over supplied values only.

Callers own custody, byte/file observations and live resource authority. These
checks neither establish those facts nor authorize publication or retirement.
"""
import hashlib
import json
import re


def _require(ok, why):
    if not ok:
        raise ValueError(why)


def _fields(value, names):
    _require(type(value) is dict and set(value) == set(names.split()), 'schema fields')


def validate_pending_binding(pending, expected):
    """Compare the existing pending binding with independently observed facts.

    result and transition_sha256 are required fields, but their relationships
    belong to the consumer/transition verifier, not this binding comparison.
    """
    _fields(pending, 'schema created_ns binding evidence')
    b = pending['binding']
    _fields(b, 'run run_id suite mode target source context_sha256 resource creation creation_sha256 transition_sha256 result current')
    _require(pending['schema'] == 1 and b['run'] == expected['run'] and b['run_id'] == expected['run_id']
             and b['source'] == expected['source'] and b['target'] == expected['target']
             and b['context_sha256'] == expected['context_sha256'] and b['resource'] == expected['resource']
             and b['creation'] == expected['creation'] and b['creation_sha256'] == expected['creation_sha256']
             and (b['suite'], b['mode']) == (expected['suite'], expected['mode'])
             and b['current'] == expected['current'], 'pending current binding changed')


def validate_preservation_ack(ack, pending, pending_fact, now_ns):
    """Validate an acknowledgement against the original pending bytes' fact.

    now_ns is supplied by the observing caller. The 60-second future allowance
    is the existing transport clock tolerance, not an execution time limit.
    """
    _fields(ack, 'schema pending_sha256 external_manifest_sha256 external_manifest')
    _require(type(ack['schema']) is int and ack['schema'] == 1 and ack['pending_sha256'] == pending_fact['sha256'],
             'stale/wrong preservation acknowledgement')
    manifest = ack['external_manifest']
    _fields(manifest, 'schema pending files copied_at_ns destination archive_sha256 archive_bytes')
    _require(manifest['schema'] == 1 and manifest['pending'] == pending_fact and manifest['files'] == pending['evidence']
             and type(manifest['copied_at_ns']) is int and pending['created_ns'] <= manifest['copied_at_ns'] <= now_ns + 60 * 10**9
             and type(manifest['archive_bytes']) is int and manifest['archive_bytes'] > 0
             and type(manifest['archive_sha256']) is str and re.fullmatch('[a-f0-9]{64}', manifest['archive_sha256'])
             and type(manifest['destination']) is str and manifest['destination'].startswith('/'),
             'external preservation manifest mismatch')
    _require(hashlib.sha256(json.dumps(manifest, sort_keys=True).encode()).hexdigest() == ack['external_manifest_sha256'],
             'external manifest hash mismatch')
    return ack
