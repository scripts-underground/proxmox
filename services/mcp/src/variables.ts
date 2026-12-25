import type { Compatibility, Descriptor, Domain, Evidence } from './data';
export interface Selection { mode: 'commit' | 'tag' | 'branch'; variable: string; value: string }
export interface ValidationError {
  code: string; variable: string; message: string; reason?: string; expected?: Domain; example?: string;
  requested_selection?: Selection; effective_selection?: Selection; blocking_variable?: string;
  default?: Descriptor['default']; variables?: string[]; evidence?: Evidence[];
  declared_target?: Compatibility['declared_target'];
}
export type Warning = string
  | { code: 'empty_uses_default'; message: string; variable: string; default_value: string | null; default: Descriptor['default'] }
  | { code: 'selection_shadowed'; message: string; requested_selection?: Selection; effective_selection?: Selection; blocking_variable?: string; default?: Descriptor['default'] };
const DEFAULT_MAX_LENGTH = 4096;
function exceedsLength(value: string, limit: number): boolean {
  if (value.length <= limit) return false;
  let count = 0;
  for (const _ of value) if (++count > limit) return true;
  return false;
}
function ipv4(value: string, cidr = false): boolean {
  const [address, prefix, extra] = value.split('/');
  return extra === undefined && /^\d{1,3}(\.\d{1,3}){3}$/.test(address) && address.split('.').every(n => +n <= 255)
    && (cidr ? prefix !== undefined && /^\d{1,2}$/.test(prefix) && +prefix >= 1 && +prefix <= 32 : prefix === undefined);
}
function ipv4Network(value: string): boolean {
  if (value === 'dhcp') return true;
  const parts = value.split('-');
  if (parts.length > 2 || !parts.every(part => ipv4(part, true))) return false;
  if (parts.length === 1) return true;

  const [[start, prefix], [end, endPrefix]] = parts.map(part => part.split('/'));
  const startOctets = start.split('.'), endOctets = end.split('.');
  // The installer iterates using Bash arithmetic, which treats leading zeros as octal.
  if (+prefix !== +endPrefix || [...startOctets, ...endOctets].some(o => /^0[0-9]/.test(o))) return false;
  for (let i = 0; i < startOctets.length; i++) {
    if (startOctets[i] !== endOctets[i]) return +startOctets[i] < +endOctets[i];
  }
  return true;
}
function absolutePath(value: string, canonical: boolean): boolean {
  return value.startsWith('/') && value !== '/' && !/[\x00-\x1f\x7f]/.test(value) && !value.includes('//')
    && (!canonical || !value.endsWith('/')) && !value.split('/').some(s => s === '.' || s === '..');
}
function trimAsciiSpaces(value: string): string {
  let start = 0, end = value.length;
  while (start < end && value[start] === ' ') start++;
  while (end > start && value[end - 1] === ' ') end--;
  return value.slice(start, end);
}
function namedSourceList(value: string): boolean {
  if (/[\x00-\x1f\x7f-\x9f]/.test(value)) return false;
  if (!trimAsciiSpaces(value)) return true;

  const names = new Set<string>();
  for (const pair of value.split(',')) {
    const separator = pair.indexOf('=');
    if (separator < 0) return false;
    const name = trimAsciiSpaces(pair.slice(0, separator));
    const address = trimAsciiSpaces(pair.slice(separator + 1));
    if (!/^[A-Za-z0-9_][A-Za-z0-9_.-]*$/.test(name) || names.has(name)) return false;
    names.add(name);
    if (address.startsWith('folder:/')) continue; // Existence and permissions are runtime checks.

    const match = /^[A-Za-z0-9_.-]+(?::([0-9]+))?$/.exec(address);
    if (!match || match[0] !== address) return false;
    const port = match[1]?.replace(/^0+/, '');
    if (port !== undefined && (port.length > 5 || +port < 1 || +port > 65_535)) return false;
  }
  return true;
}
export function domainReason(value: string, domain: Domain): string | undefined {
  if (exceedsLength(value, domain.max_length ?? DEFAULT_MAX_LENGTH)) return 'invalid_format';
  if (value.includes('\0')) return 'invalid_format'; // Environment variables cannot contain NUL.
  if (value === '' && domain.allow_empty) return;
  if (domain.kind === 'integer') {
    if (!/^(0|[1-9][0-9]*)$/.test(value)) return 'not_integer';
    if (domain.min !== undefined && BigInt(value) < BigInt(domain.min)) return 'below_minimum';
    if (domain.max !== undefined && BigInt(value) > BigInt(domain.max)) return 'above_maximum';
  }
  if (domain.kind === 'enum' && !domain.values?.includes(value)) return 'not_in_enum';
  if (domain.pattern) {
    const match = new RegExp(domain.pattern).exec(value);
    if (!match || match.index !== 0 || match[0] !== value) return 'invalid_format';
  }
  switch (domain.kind) {
    case 'git_repo': if (!/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(value)) return 'invalid_format'; break;
    case 'commit': if (!/^[a-fA-F0-9]{7,40}$/.test(value)) return 'invalid_format'; break;
    case 'git_ref':
      if (!value || value === '@' || /[\x00-\x20\x7f~^:?*\[\\]/.test(value) || /[./]$/.test(value) || /^[-/]/.test(value) || ['..', '@{', '//'].some(s => value.includes(s)) || value.split('/').some(s => s.startsWith('.') || s.endsWith('.lock'))) return 'invalid_format';
  }
  switch (domain.format) {
    case 'ipv4': if (!ipv4(value)) return 'invalid_format'; break;
    case 'ipv4_network': if (!ipv4Network(value)) return 'invalid_format'; break;
    case 'absolute_path':
    case 'canonical_absolute_path': if (!absolutePath(value, domain.format === 'canonical_absolute_path')) return 'invalid_format'; break;
    case 'named_source_list': if (!namedSourceList(value)) return 'invalid_format'; break;
  }
}
export const validDomain = (value: string, domain: Domain) => domainReason(value, domain) === undefined;

export function formatDomain(domain: Domain, fallback?: string) {
  const bound = (key: 'min' | 'max') => domain[key] === undefined ? '' : ` ${key === 'min' ? '>=' : '<='} ${domain[key]}${domain.unit ? ` ${domain.unit}` : ''}${domain.bounds_scope?.[key] ? ` (${domain.bounds_scope[key]})` : ''}`;
  const formats = {
    ipv4: ['IPv4 address without CIDR', '192.168.1.1'],
    ipv4_network: ['dhcp, IPv4/CIDR or ascending CIDR range with matching prefixes and no zero-padded octets', '192.168.1.50/24-192.168.1.60/24'],
    absolute_path: ['normalized absolute non-root path', '/var/lib/app'],
    canonical_absolute_path: ['normalized absolute non-root path without a trailing slash', '/var/lib/app'],
    named_source_list: ['comma-separated unique name=host[:port] or name=folder:/absolute/path entries (port 1-65535)', 'local=localhost:80'],
  };
  let text = domain.kind === 'integer' ? `an integer${bound('min')}${bound('max')}`
    : domain.kind === 'enum' ? `one of ${domain.values!.map(v => JSON.stringify(v)).join(', ')}`
    : domain.format ? formats[domain.format][0] : domain.kind === 'git_ref' ? 'a Git ref (no whitespace, .., @{, .lock components or leading -)'
    : domain.kind === 'git_repo' ? 'a GitHub owner/repository' : domain.kind === 'commit' ? 'a 7-40 hexadecimal commit hash' : 'a string';
  if (domain.pattern) text += ` matching ${domain.pattern}`;
  text += ` (at most ${domain.max_length ?? DEFAULT_MAX_LENGTH} characters)`;
  if (domain.allow_empty) text += '; empty is allowed';
  const generic = domain.kind === 'integer' ? String(domain.min ?? 1) : domain.kind === 'enum' ? domain.values![0]
    : domain.kind === 'git_ref' ? 'main' : domain.kind === 'git_repo' ? 'owner/repository' : domain.kind === 'commit' ? 'abc1234'
    : domain.format ? formats[domain.format][1] : 'value';
  const example = domain.example ?? (fallback !== undefined && validDomain(fallback, domain) ? fallback : generic);
  return { text, example };
}

const precedence = [ ['var_lxc_pinned_commit', 'commit'], ['var_lxc_git_tag', 'tag'], ['var_lxc_git_branch', 'branch'] ] as const;
export function resolveGitSelection(descriptors: Descriptor[], values: Record<string, string>, effective: Record<string, string | null>) {
  const byName = new Map(descriptors.map(d => [d.name, d]));
  const selection = (pair: typeof precedence[number], value: string): Selection => ({ variable: pair[0], mode: pair[1], value });
  const requestedPair = precedence.find(([name]) => byName.has(name) && Object.hasOwn(values, name) && values[name] !== '');
  const effectivePair = precedence.find(([name]) => byName.has(name) && effective[name]);
  const requested_selection = requestedPair ? selection(requestedPair, values[requestedPair[0]]) : undefined;
  const effective_selection = effectivePair ? selection(effectivePair, effective[effectivePair[0]]!) : undefined;
  const errors: ValidationError[] = [], warnings: Warning[] = [];
  if (requestedPair && effectivePair && requestedPair !== effectivePair) {
    const name = effectivePair[0], d = byName.get(name)!;
    const empty = Object.hasOwn(values, name) && values[name] === '';
    const cannotClear = empty && d.default.operator === ':-';
    errors.push({ code: cannotClear ? 'cannot_clear_default' : 'shadowed_by_default', variable: name,
      message: cannotClear ? `Empty ${name} restores default ${d.default.value} because the script uses :-; it does not clear the pin.`
        : `Requested ${requestedPair[1]} is shadowed by omitted ${name}'s default ${d.default.value} (${d.default.operator ?? 'no operator'}).${d.default.operator === ':-' ? ' Empty input also restores this default.' : ''}`,
      requested_selection, effective_selection, blocking_variable: name, default: d.default });
  }
  if (effectivePair && Object.hasOwn(values, effectivePair[0]) && values[effectivePair[0]] !== '') {
    for (const pair of precedence.slice(precedence.indexOf(effectivePair) + 1)) {
      if (!byName.has(pair[0]) || !Object.hasOwn(values, pair[0]) || !values[pair[0]]) continue;
      warnings.push({ code: 'selection_shadowed', message: `${effectivePair[1]} wins over requested ${pair[1]} checkout mode. Branch may still control the initial clone.`,
        requested_selection: selection(pair, values[pair[0]]), effective_selection, blocking_variable: effectivePair[0], default: byName.get(effectivePair[0])!.default });
    }
  }
  return { errors, warnings, requested_selection, effective_selection };
}

const osAliases = new Map([['rockylinux', 'rocky'], ['alma', 'almalinux'], ['arch', 'archlinux']]);
const osManagers = new Map([['debian', 'apt'], ['ubuntu', 'apt'], ['devuan', 'apt'], ['alpine', 'apk'], ['fedora', 'dnf'],
  ['rocky', 'dnf'], ['almalinux', 'dnf'], ['centos', 'dnf'], ['openeuler', 'dnf'], ['opensuse', 'zypper'], ['archlinux', 'pacman'], ['gentoo', 'emerge']]);
const osFamily = (os: string) => osAliases.get(os) ?? os;
export function checkCompatibility(facts: Compatibility | undefined, effective: Record<string, string | null>) {
  const errors: ValidationError[] = [], warnings: Warning[] = [];
  if (!facts || !effective.var_os || !effective.var_version) return { errors, warnings };
  const os = osFamily(effective.var_os), version = effective.var_version;
  const manager = osManagers.get(os);
  const incompatible = (message: string, evidence: Evidence[]) => errors.push({ code: 'incompatible_os', variable: 'var_os', variables: ['var_os', 'var_version'], message, evidence, declared_target: facts.declared_target });
  for (const command of facts.package_managers) {
    if (manager && command.manager !== manager) incompatible(`install_script directly invokes ${command.command}; ${effective.var_os} uses ${manager}, not ${command.manager}. This is a necessary constraint, not a support list.`, command.evidence);
  }
  for (const requirement of facts.requirements) {
    if ((requirement.os && osFamily(requirement.os) !== os) || (requirement.version && requirement.version !== version) || requirement.excluded_os?.some(excluded => osFamily(excluded) === os)) incompatible(requirement.message, requirement.evidence);
    else if (requirement.architecture || requirement.kind === 'libc') warnings.push(requirement.message);
  }
  if (!errors.length && (os !== osFamily(facts.declared_target.os) || version !== facts.declared_target.version)) warnings.push(`Target ${effective.var_os} ${version} is not verified for this script; declared default is ${facts.declared_target.os} ${facts.declared_target.version}.`);
  return { errors, warnings };
}
export function resolveValues(descriptors: Descriptor[], values: Record<string, string>) {
  const errors: ValidationError[] = [], warnings: Warning[] = [];
  const effective: Record<string, string | null> = {}, emitted: Record<string, string> = {};
  const byName = new Map(descriptors.map(v => [v.name, v]));
  const error = (code: string, variable: string, message: string) => errors.push({ code, variable, message });
  for (const [name] of Object.entries(values)) if (!byName.has(name)) error('unknown_variable', name, 'Use a name returned by get_script_variables.');
  for (const d of descriptors) {
    if (d.sensitive) {
      if (Object.hasOwn(values, d.name)) error('sensitive_variable', d.name, 'Configure this secret locally on the Proxmox host; do not send it to an agent.');
      continue;
    }
    const supplied = Object.hasOwn(values, d.name);
    const value = supplied ? values[d.name] : '';
    const fallback = d.default.kind === 'literal' ? d.default.value! : null;
    const usesDefault = !supplied || (value === '' && d.empty_semantics === 'uses_default');
    effective[d.name] = usesDefault ? fallback : value;
    if (!supplied) continue;
    if (usesDefault) {
      warnings.push({ code: 'empty_uses_default', variable: d.name, default_value: fallback, default: d.default,
        message: `Empty ${d.name} uses the default${d.default.operator ? ` (${d.default.operator})` : ''} instead of clearing it.` });
    } else {
      const reason = domainReason(value, d.domain);
      if (reason) {
        const formatted = formatDomain(d.domain, fallback ?? undefined);
        errors.push({ code: 'invalid_value', variable: d.name, reason, expected: d.domain, example: formatted.example,
          message: `${d.name} must be ${formatted.text}. Example: ${JSON.stringify(formatted.example)}.` });
      }
    }
    // The target shell can have its own value. Emit the request, not a diff against the script default.
    emitted[d.name] = value;
  }
  const selection = resolveGitSelection(descriptors, values, effective);
  errors.push(...selection.errors); warnings.push(...selection.warnings);
  return { errors, warnings, notices: validationNotices(effective), effective_values: effective, emitted,
    requested_selection: selection.requested_selection, effective_selection: selection.effective_selection };
}

function validationNotices(effective: Record<string, string | null>) {
  const notices: string[] = [];
  if (Object.values(effective).some(v => v === null)) notices.push('Host/expression defaults are unresolved; determined on the target host.');
  notices.push('Syntactic validation only; installer must check resources, templates and cross-field requirements.');
  return notices;
}
