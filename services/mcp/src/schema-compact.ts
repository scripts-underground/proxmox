type Schema = Record<string, unknown>;

const schemaMaps = new Set(['properties', 'patternProperties', 'dependentSchemas', '$defs']);
const subschemas = new Set([
  'additionalProperties', 'allOf', 'anyOf', 'contains', 'contentSchema',
  'else', 'if', 'items', 'not', 'oneOf', 'prefixItems', 'propertyNames',
  'then', 'unevaluatedItems', 'unevaluatedProperties',
]);

function isSchemaObject(value: unknown): value is Schema {
  return typeof value === 'object' && value !== null && !Array.isArray(value);
}

function compactAnyOf(branches: unknown[], optional: boolean): unknown[] {
  const flattened = branches.flatMap(branch =>
    isSchemaObject(branch) && Array.isArray(branch.anyOf) && Object.keys(branch).length === 1
      ? branch.anyOf
      : [branch]);
  if (!optional) return flattened;
  const nonNull = flattened.filter(branch =>
    !(isSchemaObject(branch) && branch.type === 'null' && Object.keys(branch).length === 1));
  return nonNull.length ? nonNull : flattened;
}

function isUnrestrictedOutputKeyword(key: string, value: unknown): boolean {
  if (!isSchemaObject(value)) return false;
  if (key === 'additionalProperties') return Object.keys(value).length === 0;
  return key === 'propertyNames' && value.type === 'string' && Object.keys(value).length === 1;
}

function compactSchema(schema: Schema, optional: boolean, output: boolean): Schema {
  const required = new Set(Array.isArray(schema.required) ? schema.required : []);
  const entries = Object.entries(schema).filter(([key, value]) =>
    key !== '$schema' &&
    !(key === 'additionalProperties' && value === true) &&
    !(output && isUnrestrictedOutputKeyword(key, value)) &&
    !(key === 'minimum' && value === Number.MIN_SAFE_INTEGER) &&
    !(key === 'maximum' && value === Number.MAX_SAFE_INTEGER));

  // Traverse subschemas only. Literal defaults, enum values and property names are data.
  return Object.fromEntries(entries.map(([key, value]) => {
    if (schemaMaps.has(key) && isSchemaObject(value)) {
      return [key, Object.fromEntries(Object.entries(value).map(([name, child]) => [
        name, isSchemaObject(child) ? compactSchema(child, key === 'properties' && !required.has(name), output) : child,
      ]))];
    }
    if (!subschemas.has(key)) return [key, value];
    if (Array.isArray(value)) {
      const children = value.map(child => isSchemaObject(child) ? compactSchema(child, false, output) : child);
      return [key, key === 'anyOf' ? compactAnyOf(children, optional && !output) : children];
    }
    return [key, isSchemaObject(value) ? compactSchema(value, false, output) : value];
  }));
}

export function compactInputSchema(schema: Schema): Schema {
  return compactSchema(schema, false, false);
}

export function compactOutputSchema(schema: Schema): Schema {
  return compactSchema(schema, false, true);
}
