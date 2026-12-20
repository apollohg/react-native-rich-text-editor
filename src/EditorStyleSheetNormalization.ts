import { processColor } from 'react-native';
import type {
    EditorStyleMap,
    NormalizedEditorStyle,
    NormalizedEditorTheme,
} from './EditorStyleSheetTypes';

const typography = [
    'fontFamily',
    'fontSize',
    'fontWeight',
    'fontStyle',
    'color',
    'lineHeight',
    'letterSpacing',
    'textDecorationLine',
    'textDecorationColor',
    'textDecorationStyle',
];

const sides = [ 'Top', 'Right', 'Bottom', 'Left' ];
const corners = [ 'TopLeft', 'TopRight', 'BottomRight', 'BottomLeft' ];

const border = [
    'borderWidth',
    'borderColor',
    'borderStyle',
    'borderRadius',
    ...sides.flatMap(side => [ `border${side}Width`, `border${side}Color` ]),
    ...corners.map(corner => `border${corner}Radius`),
];

const spacing = (prefix: string) => [
    prefix,
    `${prefix}Horizontal`,
    `${prefix}Vertical`,
    ...sides.map(side => `${prefix}${side}`),
];

const surface = [ 'backgroundColor', ...border, ...spacing('padding') ];
const box = [ ...surface, ...spacing('margin') ];
const block = [ ...typography, ...box, 'textAlign' ];
const inline = [ ...typography, 'backgroundColor' ];
const checkbox = [ ...border, 'backgroundColor', 'checkColor' ];

const fields: Record<keyof EditorStyleMap, readonly string[]> = {
    content: surface,
    text: typography,
    paragraph: block,
    h1: block,
    h2: block,
    h3: block,
    h4: block,
    h5: block,
    h6: block,
    blockquote: block,
    codeBlock: block,
    bulletList: [ ...block, 'indent', 'baseIndentMultiplier' ],
    orderedList: [ ...block, 'indent', 'baseIndentMultiplier' ],
    taskList: [ ...block, 'indent', 'baseIndentMultiplier' ],
    listItem: block,
    taskItem: block,
    listMarker: [ 'color', 'scale', 'gap', 'ordered' ],
    taskCheckbox: [ ...checkbox, 'size', 'gap', 'checked' ],
    horizontalRule: [ ...border, ...spacing('margin'), 'backgroundColor', 'height' ],
    image: [ ...box, 'resizeMode' ],
    link: inline,
    inlineCode: inline,
    bold: inline,
    italic: inline,
    underline: inline,
    strike: inline,
    highlight: inline,
    mention: [ ...inline, ...border, ...spacing('padding') ],
    placeholder: typography,
};

const enums: Record<string, readonly string[]> = {
    fontStyle: [ 'normal', 'italic' ],
    fontWeight: [ 'normal',
        'bold',
        '100',
        '200',
        '300',
        '400',
        '500',
        '600',
        '700',
        '800',
        '900' ],
    textAlign: [ 'auto',
        'left',
        'right',
        'center',
        'justify' ],
    textDecorationLine: [ 'none', 'underline', 'line-through', 'underline line-through' ],
    textDecorationStyle: [ 'solid', 'double', 'dotted', 'dashed' ],
    borderStyle: [ 'solid', 'dashed', 'dotted' ],
    resizeMode: [ 'contain', 'cover', 'stretch' ],
};

function invalid(path: string, reason: string): never {
    throw new TypeError(`Invalid editor style ${path}: ${reason}`);
}

function record(value: unknown): value is Record<string, unknown> {
    if (value == null || typeof value !== 'object' || Array.isArray(value)) {
        return false;
    }

    const prototype = Object.getPrototypeOf(value);

    return prototype === Object.prototype || prototype === null;
}

const ALPHA_SHIFT = 24;
const CHANNEL_BITS = 8;
const HEX_RADIX = 16;
const RGBA_HEX_DIGITS = 8;

export function canonicalEditorColor(value: string): string | null {
    const argb = processColor(value);

    if (typeof argb !== 'number') {
        return null;
    }

    const rgba = ((argb << CHANNEL_BITS) | (argb >>> ALPHA_SHIFT)) >>> 0;

    return `#${rgba.toString(HEX_RADIX).padStart(RGBA_HEX_DIGITS, '0')}`;
}

export function normalizeEditorColor(value: unknown, path: string): string {
    if (typeof value !== 'string') {
        return invalid(path, 'expected a color string');
    }

    return canonicalEditorColor(value) ?? invalid(path, 'unrecognized color');
}

function orderedMarker(value: unknown, path: string): Record<string, unknown> {
    if (!record(value)) {
        return invalid(path, 'expected an ordered marker object');
    }

    const result: Record<string, unknown> = {};

    for (const [ key, entry ] of Object.entries(value)) {
        if (key !== 'schemes' && key !== 'suffix') {
            invalid(`${path}.${key}`, 'unsupported property');
        }

        if (entry === undefined) {
            continue;
        }

        if (key === 'suffix') {
            if (entry !== '.' && entry !== ')') {
                invalid(`${path}.${key}`, 'expected . or )');
            }

            result[key] = entry;
        } else {
            const schemes = [ 'decimal',
                'lowerAlpha',
                'upperAlpha',
                'lowerRoman',
                'upperRoman' ];

            if (
                !Array.isArray(entry) ||
                entry.length === 0 ||
                !entry.every(item => typeof item === 'string' && schemes.includes(item))
            ) {
                invalid(`${path}.${key}`, 'expected a nonempty array of numbering schemes');
            }

            result[key] = [ ...entry ];
        }
    }

    return result;
}

function property(key: string, value: unknown, path: string): unknown {
    if (value === undefined) {
        return undefined;
    }

    if (key === 'ordered') {
        return orderedMarker(value, path);
    }

    if (key === 'checked') {
        return normalizeStyle(value, checkbox, path);
    }

    if (key === 'color' || key.endsWith('Color')) {
        return normalizeEditorColor(value, path);
    }

    if (key === 'fontFamily') {
        if (typeof value !== 'string' || value.length === 0) {
            invalid(path, 'expected a nonempty font family');
        }

        return value;
    }

    if (enums[key]) {
        const candidate = key === 'fontWeight' && typeof value === 'number' ? String(value) : value;

        if (typeof candidate !== 'string' || !enums[key].includes(candidate)) {
            invalid(path, 'unsupported value');
        }

        return candidate;
    }

    if (typeof value !== 'number' || !Number.isFinite(value)) {
        invalid(path, 'expected a finite number');
    }

    if ([ 'fontSize', 'lineHeight', 'size', 'scale' ].includes(key) && value <= 0) {
        invalid(path, 'expected a positive number');
    }

    if (!key.startsWith('margin') && key !== 'letterSpacing' && value < 0) {
        invalid(path, 'expected a nonnegative number');
    }

    return value;
}

function normalizeStyle(
    value: unknown,
    allowed: readonly string[],
    path: string
): Record<string, unknown> {
    const raw: Record<string, unknown> = {};
    const ancestors = new Set<object>();

    function append(entry: unknown, depth: number): void {
        if (entry === false || entry == null) {
            return;
        }

        if (depth > 64) {
            invalid(path, 'style arrays are nested too deeply');
        }

        if (Array.isArray(entry)) {
            if (ancestors.has(entry)) {
                invalid(path, 'cyclic style array');
            }

            ancestors.add(entry);
            entry.forEach(item => append(item, depth + 1));
            ancestors.delete(entry);

            return;
        }

        if (!record(entry)) {
            invalid(path, 'expected a style object or array');
        }

        for (const [ key, field ] of Object.entries(entry)) {
            if (!allowed.includes(key)) {
                invalid(`${path}.${key}`, 'unsupported property');
            }

            raw[key] = property(key, field, `${path}.${key}`);
        }
    }

    append(value, 0);

    const result = Object.fromEntries(
        Object.entries(raw).filter(([ , value ]) => value !== undefined)
    );

    for (const prefix of [ 'margin', 'padding' ]) {
        for (const side of sides) {
            const axis = side === 'Top' || side === 'Bottom' ? 'Vertical' : 'Horizontal';
            const resolved = raw[`${prefix}${side}`] ?? raw[`${prefix}${axis}`] ?? raw[prefix];

            if (resolved !== undefined) {
                result[`${prefix}${side}`] = resolved;
            }
        }

        delete result[prefix];
        delete result[`${prefix}Horizontal`];
        delete result[`${prefix}Vertical`];
    }

    for (const suffix of [ 'Width', 'Color' ]) {
        for (const side of sides) {
            const resolved = raw[`border${side}${suffix}`] ?? raw[`border${suffix}`];

            if (resolved !== undefined) {
                result[`border${side}${suffix}`] = resolved;
            }
        }

        delete result[`border${suffix}`];
    }

    for (const corner of corners) {
        const resolved = raw[`border${corner}Radius`] ?? raw.borderRadius;

        if (resolved !== undefined) {
            result[`border${corner}Radius`] = resolved;
        }
    }

    delete result.borderRadius;

    return result;
}

function tableTheme(value: unknown): {
    configuration: NonNullable<NormalizedEditorTheme['table']>;
    style: NormalizedEditorStyle;
} {
    if (!record(value)) {
        return invalid('table', 'expected table configuration');
    }

    const defaults = {
        minColumnWidth: 80,
        cellPadding: 8,
        borderWidth: 1,
        borderColor: '#D1D5DB',
        headerBackgroundColor: '#F3F4F6',
        selectionColor: '#3B82F633',
        resizeHandleColor: '#3B82F6',
    };

    const margins = spacing('margin');
    const allowed = [ ...Object.keys(defaults), ...margins ];

    for (const key of Object.keys(value)) {
        if (!allowed.includes(key)) {
            invalid(`table.${key}`, 'unsupported property');
        }
    }

    const result = { ...defaults };

    for (const key of [ 'minColumnWidth', 'cellPadding', 'borderWidth' ] as const) {
        const candidate = value[key];

        if (candidate !== undefined) {
            if (typeof candidate !== 'number' || !Number.isFinite(candidate) || candidate < 0 || (key === 'minColumnWidth' && candidate === 0)) {
                invalid(`table.${key}`, key === 'minColumnWidth' ? 'expected a positive number' : 'expected a nonnegative number');
            }

            result[key] = candidate;
        }
    }

    for (const key of [ 'borderColor', 'headerBackgroundColor', 'selectionColor', 'resizeHandleColor' ] as const) {
        if (value[key] !== undefined) {
            result[key] = normalizeEditorColor(value[key], `table.${key}`);
        } else {
            result[key] = normalizeEditorColor(result[key], `table.${key}`);
        }
    }

    return {
        configuration: result,
        style: normalizeStyle(
            Object.fromEntries(Object.entries(value).filter(([ key ]) => margins.includes(key))),
            margins,
            'table',
        ),
    };
}

function inlineNodeStyles(value: unknown): Record<string, NormalizedEditorStyle> {
    if (!record(value)) {
        return invalid('inlineNodes', 'expected a map of node names to styles');
    }

    const entries = Object.entries(value)
        .map(([ nodeName, style ]) => [
            nodeName,
            normalizeStyle(style, fields.mention, `inlineNodes.${nodeName}`),
        ] as const)
        .filter(([ , style ]) => Object.keys(style).length);

    return Object.fromEntries(entries);
}

export function normalizeEditorTheme(theme: unknown): NormalizedEditorTheme {
    if (!record(theme)) {
        invalid('theme', 'expected a named style map');
    }

    const styles: NonNullable<NormalizedEditorTheme['styles']> = {};
    const result: NormalizedEditorTheme = { version: 1 };

    for (const [ key, value ] of Object.entries(theme)) {
        if (key === 'rules') {
            if (value === undefined) {
                continue;
            }

            if (!Array.isArray(value)) {
                invalid('rules', 'expected an array');
            }

            result.rules = value.map((entry, index) => {
                const indexedPath = `rules[${index}]`;

                if (!record(entry)) {
                    invalid(indexedPath, 'expected a rule object');
                }

                for (const propertyName of Object.keys(entry)) {
                    if (propertyName !== 'path' && propertyName !== 'style') {
                        invalid(`${indexedPath}.${propertyName}`, 'unsupported property');
                    }
                }

                if (!Array.isArray(entry.path) || entry.path.length === 0) {
                    invalid(`${indexedPath}.path`, 'expected a nonempty array');
                }

                entry.path.forEach((element, pathIndex) => {
                    if (
                        typeof element !== 'string' ||
                        !Object.prototype.hasOwnProperty.call(fields, element)
                    ) {
                        invalid(`${indexedPath}.path[${pathIndex}]`, 'unsupported element');
                    }
                });

                if (!Object.prototype.hasOwnProperty.call(entry, 'style')) {
                    invalid(`${indexedPath}.style`, 'expected an own style property');
                }

                const target = entry.path[entry.path.length - 1] as keyof EditorStyleMap;

                return {
                    path: [ ...entry.path ],
                    style: normalizeStyle(entry.style, fields[target], `${indexedPath}.style`),
                };
            });

            continue;
        }

        if (key === 'toolbar') {
            if (value !== undefined) {
                if (!record(value)) {
                    invalid('toolbar', 'expected toolbar configuration');
                }

                result.toolbar = { ...value };
            }

            continue;
        }

        if (key === 'table') {
            if (value !== undefined) {
                const table = tableTheme(value);
                result.table = table.configuration;

                if (Object.keys(table.style).length) {
                    styles.table = table.style;
                }
            }

            continue;
        }

        if (key === 'inlineNodes') {
            if (value !== undefined) {
                const inlineNodes = inlineNodeStyles(value);

                if (Object.keys(inlineNodes).length) {
                    result.inlineNodes = inlineNodes;
                }
            }

            continue;
        }

        if (!Object.prototype.hasOwnProperty.call(fields, key)) {
            invalid(key, 'unsupported element');
        }

        const style = normalizeStyle(value, fields[key as keyof EditorStyleMap], key);

        if (Object.keys(style).length) {
            styles[key as keyof EditorStyleMap] = style;
        }
    }

    if (Object.keys(styles).length) {
        result.styles = styles;
    }

    return result;
}
