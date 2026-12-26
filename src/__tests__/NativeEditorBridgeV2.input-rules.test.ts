import { catchThrown, mockNativeModule } from './helpers/NativeEditorBridgeV2Fixture';
import { createNativeEditorDocumentHandle, type InputRules } from '../NativeEditorBridge';
import { NativeEditorEngineBoundaryError } from '../NativeEditorBoundaryError';
import { tiptapCompatibleSchema } from '../schemas';

const inline = {
    kind: 'inline',
    open: '++',
    close: '++',
    action: { type: 'setMark', markType: 'underline' },
} as const;

const heading = {
    kind: 'block',
    match: '^(#{1,6}) $',
    action: { type: 'setHeading', level: { capture: 1, as: 'length' } },
} as const;

const orderedList = { type: 'wrapInList', listType: 'orderedList' } as const;
const taskList = { type: 'wrapInList', listType: 'taskList' } as const;
const maxOrderedStart = 4_293_967_295;
const maxRules = 32;
const maxPatternBytes = 1_024;
const maxDelimiterBytes = 64;
const emojiBytes = 4;
const pattern = '😀'.repeat(maxPatternBytes / emojiBytes);
const delimiter = '😀'.repeat(maxDelimiterBytes / emojiBytes);

function createWithRules(inputRules?: InputRules): void {
    createNativeEditorDocumentHandle({
        initialization: { type: 'localEmpty' },
        schema: tiptapCompatibleSchema,
        policy: { inputFilter: '[^~]', inputRules },
    }).destroy();
}

function expectInvalid(inputRules: unknown, path?: string): void {
    const error = catchThrown(() => createWithRules(inputRules as InputRules));
    expect(error).toBeInstanceOf(NativeEditorEngineBoundaryError);
    expect(error).toMatchObject({ code: 'CONFIG_INVALID' });

    if (path !== undefined) {
        expect(error).toMatchObject({ message: expect.stringContaining(path) });
    }

    expect(mockNativeModule.editorV2Create).not.toHaveBeenCalled();
}

describe('native typing shortcuts at handle creation', () => {
    it('preserves Rust patterns, literal delimiters and order with or without a preset', () => {
        const rules = Object.freeze([
            heading,
            { kind: 'block', match: '^title $', action: { type: 'setHeading', level: 1 } },
            {
                kind: 'block',
                match: '^h([1-6]) $',
                action: { type: 'setHeading', level: { capture: 1, as: 'integer' } },
            },
            {
                kind: 'block',
                match: '^(?P<start>[0-9]+)\\) $',
                action: { ...orderedList, start: { capture: 1, as: 'integer' } },
            },
            inline,
            {
                kind: 'block',
                match: '^\\[([ xX])\\] $',
                action: { ...taskList, checked: { capture: 1, as: 'checkbox' } },
            },
            { kind: 'block', match: '^todo $', action: { ...taskList, checked: false } },
            { kind: 'block', match: '^zero $', action: { ...orderedList, start: 0 } },
        ] as const);

        createWithRules();
        createWithRules({ preset: 'markdown' });
        createWithRules({ preset: 'markdown', rules: [] });
        createWithRules({ rules });
        createWithRules({ preset: 'markdown', rules });

        const policies = mockNativeModule.editorV2Create.mock.calls.map(
            ([ json ]: [string]) => JSON.parse(json).policy
        );

        expect(policies).toStrictEqual([
            { inputFilter: '[^~]' },
            { inputFilter: '[^~]', inputRules: { preset: 'markdown' } },
            { inputFilter: '[^~]', inputRules: { preset: 'markdown', rules: [] } },
            { inputFilter: '[^~]', inputRules: { rules } },
            { inputFilter: '[^~]', inputRules: { preset: 'markdown', rules } },
        ]);
    });

    it('admits the inclusive rule count, UTF-8 byte limits and maximum ordered list start', () => {
        const rules = [
            { ...heading, match: pattern, action: { ...orderedList, start: maxOrderedStart } },
            ...Array.from({ length: maxRules - 1 }, () => ({
                ...inline,
                open: delimiter,
                close: delimiter,
            })),
        ];

        createWithRules({ preset: 'markdown', rules });

        const [ json ] = mockNativeModule.editorV2Create.mock.calls[0];
        expect(JSON.parse(json).policy.inputRules.rules).toStrictEqual(rules);
    });

    it.each([
        [ 'null config', null ],
        [ 'missing preset and rules', {} ],
        [ 'empty rules only', { rules: [] } ],
        [ 'unknown preset', { preset: 'gfm' } ],
        [ 'null preset', { preset: null, rules: [ inline ] } ],
        [ 'null rules', { preset: 'markdown', rules: null } ],
        [ 'unknown property', { preset: 'markdown', onMatch: undefined } ],
        [ 'sparse rules', { rules: new Array(1) } ],
        [ 'extra array keys', { rules: Object.assign([ inline ], { extra: true }) } ],
        [ 'too many rules', { rules: Array(maxRules + 1).fill(inline) } ],
    ])('rejects %s before invoking native', (_, config) => {
        expectInvalid(config);
    });

    it.each([
        [ 'a JS regex', { ...heading, match: /^#+ $/ } ],
        [ 'a callback', { ...inline, action: () => inline.action } ],
        [ 'an inherited action', { ...inline, action: Object.create(inline.action) } ],
        [ 'an unexpected rule key', { ...inline, match: undefined } ],
        [ 'an unexpected action key', { ...inline, action: { ...inline.action, attrs: {} } } ],
        [ 'a missing mark', { ...inline, action: { type: 'setMark' } } ],
        [ 'an empty opener', { ...inline, open: '' } ],
        [ 'a multiline closer', { ...inline, close: '+\r\n+' } ],
        [ 'an oversized closer', { ...inline, close: delimiter + 'a' } ],
        [ 'an oversized pattern', { ...heading, match: pattern + 'a' } ],
        [ 'a mark on a block', { ...heading, action: inline.action } ],
        [ 'a heading on inline text', { ...inline, action: heading.action } ],
    ])('reports the offending rule index for %s', (_, rule) => {
        expectInvalid({ rules: [ inline, rule ] }, 'policy.inputRules.rules[1]');
    });

    it.each([
        [ 'a zero capture', { ...heading.action, level: { capture: 0, as: 'integer' } } ],
        [ 'a fractional capture', { ...orderedList, start: { capture: 1.5, as: 'integer' } } ],
        [
            'an unexpected capture key',
            { ...taskList, checked: { capture: 1, as: 'checkbox', extra: false } },
        ],
        [ 'a checkbox heading', { ...heading.action, level: { capture: 1, as: 'checkbox' } } ],
        [ 'an invalid heading level', { ...heading.action, level: 7 } ],
        [ 'a negative start', { ...orderedList, start: -1 } ],
        [ 'an overflowing start', { ...orderedList, start: maxOrderedStart + 1 } ],
        [ 'an incompatible pair of attributes', { ...orderedList, start: 0, checked: false } ],
        [ 'a length for a list number', { ...orderedList, start: { capture: 1, as: 'length' } } ],
        [ 'an integer for a checkbox', { ...taskList, checked: { capture: 1, as: 'integer' } } ],
        [ 'a null checkbox', { ...taskList, checked: null } ],
    ])('rejects %s in a block action', (_, action) => {
        expectInvalid({ rules: [ { ...heading, action } ] }, 'policy.inputRules.rules[0].action');
    });

    it('rejects nested getters and serialization hooks without executing them', () => {
        const hook = jest.fn();
        const accessor = { get: hook, enumerable: true };
        const array = Object.defineProperty([ inline ], '0', accessor);
        const capture = Object.defineProperty({ as: 'length' }, 'capture', accessor);

        expectInvalid({ rules: array }, 'policy.inputRules.rules[0]');

        expectInvalid(
            { rules: [ { ...heading, action: { ...heading.action, level: capture } } ] },
            'policy.inputRules.rules[0].action.level.capture'
        );

        expectInvalid({ rules: [ { ...inline, action: { ...inline.action, toJSON: hook } } ] });
        expect(hook).not.toHaveBeenCalled();
    });
});
