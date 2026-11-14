import type { Descriptor, Domain } from './data';
export interface ValidationError { code: string; variable: string; message: string }
function ipv4(value: string, cidr = false): boolean {
  const [address, prefix, extra] = value.split('/');
  return extra === undefined && /^\d{1,3}(\.\d{1,3}){3}$/.test(address) && address.split('.').every(n => +n <= 255)
    && (cidr ? prefix !== undefined && /^\d{1,2}$/.test(prefix) && +prefix >= 1 && +prefix <= 32 : prefix === undefined);
}
export function validDomain(value: string, domain: Domain): boolean {
  if (value.includes('\0')) return false; // An environment variable cannot contain NUL.
  if (value === '' && domain.allow_empty) return true;
  if (domain.pattern) {
    const match = new RegExp(domain.pattern).exec(value);
    if (!match || match.index !== 0 || match[0] !== value) return false;
  }
  if (domain.max_length && [...value].length > domain.max_length) return false;
  switch (domain.kind) {
    case 'enum': if (!domain.values?.includes(value)) return false; break;
    case 'integer':
      if (!/^\d+$/.test(value)) return false;
      if ((domain.min !== undefined && BigInt(value) < BigInt(domain.min)) || (domain.max !== undefined && BigInt(value) > BigInt(domain.max))) return false;
      break;
    case 'git_repo': if (!/^[A-Za-z0-9_.-]+\/[A-Za-z0-9_.-]+$/.test(value)) return false; break;
    case 'commit': if (!/^[a-fA-F0-9]{7,40}$/.test(value)) return false; break;
    case 'git_ref':
      if (!value || value === '@' || /[\x00-\x20\x7f~^:?*\[\\]/.test(value) || /[./]$/.test(value) || /^[-/]/.test(value) || ['..', '@{', '//'].some(s => value.includes(s)) || value.split('/').some(s => s.startsWith('.') || s.endsWith('.lock'))) return false;
  }
  switch (domain.format) {
    case 'ipv4': return ipv4(value);
    case 'ipv4_network': return value === 'dhcp' || (value.split('-').length <= 2 && value.split('-').every(s => ipv4(s, true)));
    case 'absolute_path': return value.startsWith('/') && value !== '/' && !/[\x00-\x1f\x7f]/.test(value) && !value.includes('//') && !value.split('/').some(s => s === '.' || s === '..');
  }
  return true;
}
export function resolveValues(descriptors: Descriptor[], values: Record<string, string>) {
  const errors: ValidationError[] = [], warnings: string[] = [];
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
    if (supplied && !usesDefault && !validDomain(value, d.domain)) error('invalid_value', d.name, `Value does not match its ${d.domain.kind} domain. Read get_script_variables for constraints.`);
    if (supplied && !usesDefault && value !== fallback) emitted[d.name] = value;
  }
  const precedence = ['var_lxc_pinned_commit', 'var_lxc_git_tag', 'var_lxc_git_branch'];
  const selected = precedence.findIndex(name => Object.hasOwn(values, name) && values[name] !== '');
  if (selected >= 0) {
    for (const name of precedence.slice(0, selected)) {
      const d = byName.get(name);
      if (!d || !effective[name]) continue;
      if (d.default.operator === ':-' && d.default.value && (!Object.hasOwn(values, name) || values[name] === '')) {
        error('cannot_clear_default', name, 'A nonempty :- default overrides the requested git selection and cannot be cleared with an empty value.');
      } else warnings.push(`${name} takes precedence over ${precedence[selected]}.`);
    }
  }
  if (Object.values(effective).some(v => v === null)) warnings.push('Expression and host-derived defaults remain unresolved (null); the target host determines them.');
  warnings.push('Domain validation is syntactic; host resources, templates and application cross-field requirements still need installer checks.');
  return { errors, warnings, effective_values: effective, emitted };
}
