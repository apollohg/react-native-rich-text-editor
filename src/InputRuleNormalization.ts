import {
    invalidV2JsonValue,
    ownV2JsonDataValue,
    utf8V2JsonByteLength,
    v2JsonArrayLength,
} from './NativeEditorCreateJson';
import {
    isV2CreateRecord,
    normalizeV2CreateRecord,
    V2_CREATE_ENVELOPE_MAX_BYTES,
    V2_CREATE_MAX_U32,
} from './NativeEditorCreateValidation';
import { nativeEditorV2U32 } from './NativeEditorResultNormalization';
import { HARD_EDITOR_RESOURCE_LIMITS } from './ResourceLimits';
import { HEADING_LEVELS } from './schemaPresets';

const MAX_INPUT_RULES = 32;
const MAX_PATTERN_BYTES = 1_024;
const MAX_DELIMITER_BYTES = 64;
const MAX_ORDERED_LIST_START = V2_CREATE_MAX_U32 - HARD_EDITOR_RESOURCE_LIMITS.maxDocumentNodes;
const INPUT_RULES_LABEL = 'policy.inputRules';
const INPUT_RULES_KEYS = new Set([ 'preset', 'rules' ]);
const CAPTURE_KEYS = new Set([ 'capture', 'as' ]);
const MARK_KEYS = new Set([ 'type', 'markType' ]);

const RULE_KEYS = new Map<unknown, ReadonlySet<string>>([
    [ 'block', new Set([ 'kind', 'match', 'action' ]) ],
    [ 'inline', new Set([ 'kind', 'open', 'close', 'action' ]) ],
]);

const BLOCK_ACTION_KEYS = new Map<unknown, ReadonlySet<string>>([
    [ 'setHeading', new Set([ 'type', 'level' ]) ],
    [ 'wrapInList', new Set([ 'type', 'listType', 'start', 'checked' ]) ],
]);

function normalizeVariant(
    value: unknown,
    label: string,
    tag: 'kind' | 'type',
    variants: ReadonlyMap<unknown, ReadonlySet<string>>
): Record<string, unknown> {
    if (!isV2CreateRecord(value)) {
        invalidV2JsonValue(label);
    }

    const variant = ownV2JsonDataValue(value, tag, label);
    const keys = variants.get(variant);

    if (keys === undefined) {
        invalidV2JsonValue(`${label}.${tag}`);
    }

    const normalized = normalizeV2CreateRecord(value, keys, label);

    if (normalized[tag] !== variant) {
        invalidV2JsonValue(`${label}.${tag}`);
    }

    return normalized;
}

function requireRuleString(
    value: unknown,
    label: string,
    maxBytes = V2_CREATE_ENVELOPE_MAX_BYTES
): asserts value is string {
    if (
        typeof value !== 'string' ||
        value.length === 0 ||
        value.length > maxBytes ||
        utf8V2JsonByteLength(value) > maxBytes
    ) {
        invalidV2JsonValue(label);
    }
}

function normalizeCapture(
    value: unknown,
    label: string,
    conversions: readonly string[]
): Record<string, unknown> {
    const capture = normalizeV2CreateRecord(value, CAPTURE_KEYS, label);
    const group = nativeEditorV2U32(capture.capture);

    if (
        group === null ||
        group === 0 ||
        typeof capture.as !== 'string' ||
        !conversions.includes(capture.as)
    ) {
        invalidV2JsonValue(label);
    }

    return capture;
}

function normalizeBlockAction(value: unknown, label: string): Record<string, unknown> {
    const action = normalizeVariant(value, label, 'type', BLOCK_ACTION_KEYS);

    if (action.type === 'setHeading') {
        if (!HEADING_LEVELS.some(level => level === action.level)) {
            action.level = normalizeCapture(action.level, `${label}.level`, [ 'length', 'integer' ]);
        }

        return action;
    }

    requireRuleString(action.listType, `${label}.listType`);

    if (action.start !== undefined && action.checked !== undefined) {
        invalidV2JsonValue(label);
    }

    if (typeof action.start === 'number') {
        if (nativeEditorV2U32(action.start) === null || action.start > MAX_ORDERED_LIST_START) {
            invalidV2JsonValue(`${label}.start`);
        }
    } else if (action.start !== undefined) {
        action.start = normalizeCapture(action.start, `${label}.start`, [ 'integer' ]);
    }

    if (action.checked !== undefined && typeof action.checked !== 'boolean') {
        action.checked = normalizeCapture(action.checked, `${label}.checked`, [ 'checkbox' ]);
    }

    return action;
}

function normalizeRule(value: unknown, label: string): Record<string, unknown> {
    const rule = normalizeVariant(value, label, 'kind', RULE_KEYS);
    const actionLabel = `${label}.action`;

    if (rule.kind === 'block') {
        requireRuleString(rule.match, `${label}.match`, MAX_PATTERN_BYTES);
        rule.action = normalizeBlockAction(rule.action, actionLabel);
    } else {
        for (const key of [ 'open', 'close' ]) {
            const delimiter = rule[key];
            requireRuleString(delimiter, `${label}.${key}`, MAX_DELIMITER_BYTES);

            if (/[\r\n]/.test(delimiter)) {
                invalidV2JsonValue(`${label}.${key}`);
            }
        }

        const action = normalizeV2CreateRecord(rule.action, MARK_KEYS, actionLabel);

        if (action.type !== 'setMark') {
            invalidV2JsonValue(`${actionLabel}.type`);
        }

        requireRuleString(action.markType, `${actionLabel}.markType`);
        rule.action = action;
    }

    return rule;
}

export function normalizeInputRules(value: unknown): Record<string, unknown> {
    const config = normalizeV2CreateRecord(value, INPUT_RULES_KEYS, INPUT_RULES_LABEL);
    const { preset, rules } = config;

    if (preset !== undefined && preset !== 'markdown') {
        invalidV2JsonValue(`${INPUT_RULES_LABEL}.preset`);
    }

    if (rules === undefined && preset !== undefined) {
        return config;
    }

    const label = `${INPUT_RULES_LABEL}.rules`;

    if (!Array.isArray(rules)) {
        invalidV2JsonValue(label);
    }

    const length = v2JsonArrayLength(rules, label);

    if (
        (length === 0 && preset === undefined) ||
        length > MAX_INPUT_RULES ||
        Reflect.ownKeys(rules).length !== length + 1
    ) {
        invalidV2JsonValue(label);
    }

    const normalized: unknown[] = [];
    Object.setPrototypeOf(normalized, null);

    for (let index = 0; index < length; index += 1) {
        const ruleLabel = `${label}[${index}]`;
        normalized[index] = normalizeRule(ownV2JsonDataValue(rules, index, ruleLabel), ruleLabel);
    }

    config.rules = normalized;

    return config;
}
