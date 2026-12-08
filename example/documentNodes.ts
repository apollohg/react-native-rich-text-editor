import type {
    DocumentJSON,
    NodeSpec,
    SchemaDefinition,
} from '@apollohg/react-native-rich-text-editor';

export type MarkJSON = { type: string; attrs?: Record<string, unknown> };

export const BOLD: MarkJSON = { type: 'bold' };
export const ITALIC: MarkJSON = { type: 'italic' };
export const UNDERLINE: MarkJSON = { type: 'underline' };
export const STRIKE: MarkJSON = { type: 'strike' };

export function link(href: string): MarkJSON {
    return { type: 'link', attrs: { href } };
}

export const STATUS_NODE_NAME = 'status';

export const STATUS_STATES = [
    {
        state: 'planned',
        label: 'Planned',
    },
    {
        state: 'in-progress',
        label: 'In progress',
    },
    {
        state: 'done',
        label: 'Done',
    },
] as const;

export type StatusEntry = (typeof STATUS_STATES)[number];

export function statusNodeSpec(): NodeSpec {
    return {
        name: STATUS_NODE_NAME,
        content: 'text*',
        group: 'inline',
        role: 'inline',
        attrs: { state: { default: STATUS_STATES[0].state } },
    };
}

export function withStatusSchema(schema: SchemaDefinition): SchemaDefinition {
    return { ...schema, nodes: [ ...schema.nodes, statusNodeSpec() ] };
}

export function nextStatus(currentState: unknown): StatusEntry {
    const currentIndex = STATUS_STATES.findIndex(entry => entry.state === currentState);

    return STATUS_STATES[(currentIndex + 1) % STATUS_STATES.length];
}

export function statusNode(entry: StatusEntry): DocumentJSON {
    return {
        type: STATUS_NODE_NAME,
        attrs: { state: entry.state },
        content: [ text(entry.label) ],
    };
}

export function text(value: string, ...marks: readonly MarkJSON[]): DocumentJSON {
    return marks.length === 0
        ? { type: 'text', text: value }
        : { type: 'text', text: value, marks };
}

export function paragraph(...content: readonly DocumentJSON[]): DocumentJSON {
    return content.length === 0 ? { type: 'paragraph' } : { type: 'paragraph', content };
}

export function heading(level: number, title: string): DocumentJSON {
    return { type: 'heading', attrs: { level }, content: [ text(title) ] };
}

export function listItem(...content: readonly DocumentJSON[]): DocumentJSON {
    return { type: 'list_item', content };
}

export function bulletList(...items: readonly DocumentJSON[]): DocumentJSON {
    return { type: 'bullet_list', content: items };
}

export function orderedList(...items: readonly DocumentJSON[]): DocumentJSON {
    return { type: 'ordered_list', content: items };
}

export function blockquote(...content: readonly DocumentJSON[]): DocumentJSON {
    return { type: 'blockquote', content };
}

export function codeBlock(language: string, source: string): DocumentJSON {
    return { type: 'codeBlock', attrs: { language }, content: [ text(source) ] };
}

export function image(src: string, alt: string): DocumentJSON {
    return { type: 'image', attrs: { src, alt } };
}

export function documentOf(...content: readonly DocumentJSON[]): DocumentJSON {
    return { type: 'doc', content };
}
