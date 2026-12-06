import type { DocumentJSON } from './NativeEditorBridge';
import { RESERVED_WIRE_NODE_TYPES } from './atomPolicy';
import type { SchemaDefinition } from './schemaDefinition';
import { prosemirrorSchema, tiptapCompatibleSchema } from './schemaPresets';

const SCHEMA_PRESETS: readonly { name: string; schema: SchemaDefinition }[] = [
    { name: 'tiptapCompatibleSchema', schema: tiptapCompatibleSchema },
    { name: 'prosemirrorSchema', schema: prosemirrorSchema },
];

const warnedMessages = new Set<string>();

function declaredNodeTypes(schema: SchemaDefinition): Set<string> {
    return new Set(schema.nodes.map(node => node.name));
}

function parseDocumentSource(source: DocumentJSON | string): unknown {
    if (typeof source !== 'string') {
        return source;
    }

    try {
        return JSON.parse(source);
    } catch (error) {
        if (error instanceof SyntaxError) {
            return null;
        }

        throw error;
    }
}

export function findUndeclaredNodeTypes(document: unknown, schema: SchemaDefinition): string[] {
    const declared = declaredNodeTypes(schema);
    const undeclared = new Set<string>();
    const pending: unknown[] = [ document ];

    while (pending.length > 0) {
        const node = pending.pop();

        if (node === null || typeof node !== 'object') {
            continue;
        }

        const { type, content } = node as { type?: unknown; content?: unknown };

        if (typeof type === 'string' && !declared.has(type) && !RESERVED_WIRE_NODE_TYPES.has(type)) {
            undeclared.add(type);
        }

        if (Array.isArray(content)) {
            for (const child of content) {
                pending.push(child);
            }
        }
    }

    return [ ...undeclared ].sort();
}

export function warnUndeclaredNodeTypes(
    component: string,
    source: DocumentJSON | string,
    schema: SchemaDefinition
): void {
    const undeclared = findUndeclaredNodeTypes(parseDocumentSource(source), schema);

    if (undeclared.length === 0) {
        return;
    }

    const matchingPreset = SCHEMA_PRESETS.find(preset => {
        const presetTypes = declaredNodeTypes(preset.schema);

        return undeclared.every(type => presetTypes.has(type));
    });

    const typeList = undeclared.map(type => `'${type}'`).join(', ');
    const hint = matchingPreset
        ? ` These names match ${matchingPreset.name}; pass schema={${matchingPreset.name}}.`
        : '';
    const message =
        `${component}: the schema does not declare node types ${typeList}, so they render as placeholder chips.${hint}`;

    if (warnedMessages.has(message)) {
        return;
    }

    warnedMessages.add(message);
    console.warn(message);
}
