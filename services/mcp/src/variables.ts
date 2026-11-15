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
function ipv4(value: string, cidr = false): boolean {
  const [address, prefix, extra] = value.split('/');
  return extra === undefined && /^\d{1,3}(\.\d{1,3}){3}$/.test(address) && address.split('.').every(n => +n <= 255)
    && (cidr ? prefix !== undefined && /^\d{1,2}$/.test(prefix) && +prefix >= 1 && +prefix <= 32 : prefix === undefined);
}
export function domainReason(value: string, domain: Domain): string | undefined {
  if (value.includes('\0')) return 'invalid_format'; // Environment variables cannot contain NUL.
  if (value === '' && domain.allow_empty) return;
  if (domain.kind === 'integer') {
    if (!/^\d+$/.test(value)) return 'not_integer';
    if (domain.min !== undefined && BigInt(value) < BigInt(domain.min)) return 'below_minimum';
    if (domain.max !== undefined && BigInt(value) > BigInt(domain.max)) return 'above_maximum';
  }
  if (domain.kind === 'enum' && !domain.values?.includes(value)) return 'not_in_enum';
  if (domain.pattern) {
    const match = new RegExp(domain.pattern).exec(value);
    if (!match || match.index !== 0 || match[0] !== value) return 'invalid_format';
  }
  if (domain.max_length && [...value].length > domain.max_length) return 'invalid_format';
  switch (domain.kind) {
    case 'git_repo': if (!/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(value)) return 'invalid_format'; break;
    case 'commit': if (!/^[a-fA-F0-9]{7,40}$/.test(value)) return 'invalid_format'; break;
    case 'git_ref':
      if (!value || value === '@' || /[\x00-\x20\x7f~^:?*\[\\]/.test(value) || /[./]$/.test(value) || /^[-/]/.test(value) || ['..', '@{', '//'].some(s => value.includes(s)) || value.split('/').some(s => s.startsWith('.') || s.endsWith('.lock'))) return 'invalid_format';
  }
  switch (domain.format) {
    case 'ipv4': if (!ipv4(value)) return 'invalid_format'; break;
    case 'ipv4_network': if (!(value === 'dhcp' || (value.split('-').length <= 2 && value.split('-').every(s => ipv4(s, true))))) return 'invalid_format'; break;
    case 'absolute_path': if (!(value.startsWith('/') && value !== '/' && !/[\x00-\x1f\x7f]/.test(value) && !value.includes('//') && !value.split('/').some(s => s === '.' || s === '..'))) return 'invalid_format'; break;
  }
}
export const validDomain = (value: string, domain: Domain) => domainReason(value, domain) === undefined;

export function formatDomain(domain: Domain, fallback?: string) {
  const bound = (key: 'min' | 'max') => domain[key] === undefined ? '' : ` ${key === 'min' ? '>=' : '<='} ${domain[key]}${domain.unit ? ` ${domain.unit}` : ''}${domain.bounds_scope?.[key] ? ` (${domain.bounds_scope[key]})` : ''}`;
  const formats = { ipv4: 'IPv4 address without CIDR', ipv4_network: 'dhcp, IPv4/CIDR or start/end CIDR range', absolute_path: 'normalized absolute non-root path' };
  let text = domain.kind === 'integer' ? `an integer${bound('min')}${bound('max')}`
    : domain.kind === 'enum' ? `one of ${domain.values!.map(v => JSON.stringify(v)).join(', ')}`
    : domain.format ? formats[domain.format] : domain.kind === 'git_ref' ? 'a Git ref (no whitespace, .., @{, .lock components or leading -)'
    : domain.kind === 'git_repo' ? 'a GitHub owner/repository' : domain.kind === 'commit' ? 'a 7-40 hexadecimal commit hash' : 'a string';
  if (domain.pattern) text += ` matching ${domain.pattern}`;
  if (domain.max_length) text += ` (at most ${domain.max_length} characters)`;
  if (domain.allow_empty) text += '; empty is allowed';
  const generic = domain.kind === 'integer' ? String(domain.min ?? 1) : domain.kind === 'enum' ? domain.values![0]
    : domain.kind === 'git_ref' ? 'main' : domain.kind === 'git_repo' ? 'owner/repository' : domain.kind === 'commit' ? 'abc1234'
    : domain.format === 'ipv4' ? '192.168.1.1' : domain.format === 'ipv4_network' ? '192.168.1.50/24-192.168.1.60/24' : domain.format === 'absolute_path' ? '/var/lib/app' : 'value';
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

function osFamily(os: string) {
  return ({ rockylinux: 'rocky', alma: 'almalinux', arch: 'archlinux' } as Record<string, string>)[os] ?? os;
}
export function checkCompatibility(facts: Compatibility | undefined, effective: Record<string, string | null>) {
  const errors: ValidationError[] = [], warnings: Warning[] = [];
  if (!facts || !effective.var_os || !effective.var_version) return { errors, warnings };
  const os = osFamily(effective.var_os), version = effective.var_version;
  const manager = ({ debian: 'apt', ubuntu: 'apt', devuan: 'apt', alpine: 'apk', fedora: 'dnf', rocky: 'dnf', almalinux: 'dnf', centos: 'dnf', openeuler: 'dnf', opensuse: 'zypper', archlinux: 'pacman', gentoo: 'emerge' } as Record<string, string>)[os];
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
    const value = values[d.name];
    const fallback = d.default.kind === 'literal' ? d.default.value! : null;
    const usesDefault = !supplied || (value === '' && d.empty_semantics === 'uses_default');
    effective[d.name] = usesDefault ? fallback : value;
    if (supplied && value === '' && d.empty_semantics === 'uses_default') {
      warnings.push({ code: 'empty_uses_default', variable: d.name, default_value: fallback, default: d.default,
        message: `Empty ${d.name} uses the default${d.default.operator ? ` (${d.default.operator})` : ''} instead of clearing it; the empty override is not emitted.` });
    }
    if (supplied && !usesDefault) {
      const reason = domainReason(value, d.domain);
      if (reason) {
        const formatted = formatDomain(d.domain, fallback ?? undefined);
        errors.push({ code: 'invalid_value', variable: d.name, reason, expected: d.domain, example: formatted.example,
          message: `${d.name} must be ${formatted.text}. Example: ${JSON.stringify(formatted.example)}.` });
      }
    }
    if (supplied && !usesDefault && value !== fallback) emitted[d.name] = value;
  }
  const selection = resolveGitSelection(descriptors, values, effective);
  errors.push(...selection.errors); warnings.push(...selection.warnings);
  if (Object.values(effective).some(v => v === null)) warnings.push('Expression and host-derived defaults remain unresolved (null); the target host determines them.');
  warnings.push('Domain validation is syntactic; host resources, templates and application cross-field requirements still need installer checks.');
  return { errors, warnings, effective_values: effective, emitted, requested_selection: selection.requested_selection, effective_selection: selection.effective_selection };
}
