import { type InputRule, type InputRules, type NativeEditorCreateConfig } from '../index';

const rules: readonly InputRule[] = [
    {
        kind: 'block',
        match: '^(#{1,6}) $',
        action: { type: 'setHeading', level: { capture: 1, as: 'length' } },
    },
    {
        kind: 'block',
        match: '^h([1-6]) $',
        action: { type: 'setHeading', level: { capture: 1, as: 'integer' } },
    },
    {
        kind: 'block',
        match: '^([0-9]+)\\) $',
        action: {
            type: 'wrapInList',
            listType: 'ordered_list',
            start: { capture: 1, as: 'integer' },
        },
    },
    {
        kind: 'block',
        match: '^\\[([ xX])\\] $',
        action: {
            type: 'wrapInList',
            listType: 'taskList',
            checked: { capture: 1, as: 'checkbox' },
        },
    },
    {
        kind: 'inline',
        open: '++',
        close: '++',
        action: { type: 'setMark', markType: 'underline' },
    },
] as const;

const policies: NativeEditorCreateConfig['policy'][] = [
    { inputRules: { preset: 'markdown' } },
    { inputRules: { rules } },
    { inputRules: { preset: 'markdown', rules }, inputFilter: '[a-z]' },
];

void policies;

// @ts-expect-error a preset or custom rules are required
const empty: InputRules = {};
void empty;

const invalidActions: InputRule['action'][] = [
    // @ts-expect-error heading levels run from one to six
    { type: 'setHeading', level: 7 },
    // @ts-expect-error an ordered list and a task list require different attributes
    { type: 'wrapInList', listType: 'tasks', start: 1, checked: true },
    // @ts-expect-error start requires an integer capture
    { type: 'wrapInList', listType: 'steps', start: { capture: 1, as: 'length' } },
    // @ts-expect-error checked requires a checkbox capture
    { type: 'wrapInList', listType: 'tasks', checked: { capture: 1, as: 'integer' } },
];

void invalidActions;

const setHeading = { type: 'setHeading', level: 1 } as const;

// @ts-expect-error inline rules apply marks only
const invalidInline: InputRule = { kind: 'inline', open: '!', close: '!', action: setHeading };
void invalidInline;
