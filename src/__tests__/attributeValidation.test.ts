import {
    validateAttributeSpec,
    validateAttribute,
    validateAttributes,
} from '../attributeValidation';

test.each([
    [ { type: 'string' }, 1 ],
    [ { type: 'boolean' }, 'true' ],
    [ { type: 'object' }, [] ],
    [ { type: 'object' }, null ],
    [ { type: 'array' }, {} ],
    [ { type: 'number', min: 0 }, -1 ],
    [ { type: 'string', max: 1 }, 'ab' ],
    [ { type: 'array', min: 1 }, [] ],
    [ { enum: [ 'a', 'b' ] }, 'c' ],
] as const)('rejects invalid value for %j', (spec, value) => {
    expect(() => validateAttribute(value, spec, 'value')).toThrow(/value/);
});

test.each([
    { type: 'other' },
    { type: 'number', min: 2, max: 1 },
    { type: 'string', min: -1 },
    { type: 'array', max: 1.5 },
    { type: 'boolean', min: 1 },
    { enum: [] },
    { type: 'number', enum: [ 'one' ] },
    { type: 'number', default: null },
])('rejects invalid declaration %j', spec => {
    expect(() => validateAttributeSpec(spec as never, 'value')).toThrow(/value/);
});

test('defaults, required attrs, unicode lengths and structural enums are honored', () => {
    expect(() => validateAttributes({}, { id: { type: 'string' } })).toThrow(/required/);
    expect(() => validateAttributes({}, { n: { type: 'number', default: 1 } })).not.toThrow();
    expect(() => validateAttribute('🙂', { type: 'string', max: 1 }, 'emoji')).not.toThrow();

    expect(() =>
        validateAttribute({ b: 2, a: 1 }, { type: 'object', enum: [ { a: 1, b: 2 } ] }, 'record')).not.toThrow();
});

test('rejects mixed enum types and non-JSON attribute values', () => {
    expect(() => validateAttributeSpec({ enum: [ 1, '1' ] }, 'choice')).toThrow();

    for (const value of [ { n: undefined }, { n: NaN }, new Date(), () => 1 ]) {
        expect(() => validateAttribute(value, {}, 'value')).toThrow();
    }

    const circular: Record<string, unknown> = {};
    circular.self = circular;
    expect(() => validateAttributeSpec({ default: circular }, 'value')).toThrow();
});

test('supports nullable enums without accepting mixed non-null types', () => {
    const spec = { default: null, enum: [null, 'left', 'center', 'right'] };
    expect(() => validateAttributeSpec(spec, 'textAlign')).not.toThrow();
    for (const value of spec.enum) {
        expect(() => validateAttribute(value, spec, 'textAlign')).not.toThrow();
    }
    expect(() => validateAttribute('justify', spec, 'textAlign')).toThrow();
    expect(() => validateAttributeSpec({ enum: [null, 'left', 1] }, 'textAlign')).toThrow();
});

test('validates nullable enums after native-create normalization removes array prototypes', () => {
    const values = Object.setPrototypeOf([null, 'left', 'center', 'right'], null);
    const spec = { default: null, enum: values };
    expect(() => validateAttributeSpec(spec, 'textAlign')).not.toThrow();
    expect(() => validateAttribute('center', spec, 'textAlign')).not.toThrow();
    expect(() => validateAttribute('justify', spec, 'textAlign')).toThrow();
});

test.each([
    [ 'number|null', null, [ 7, 7.5, null ], [ '7', true, {} ] ],
    [ 'boolean', false, [ true, false ], [ 'true', 1, null ] ],
    [ 'string|null', '', [ '7', '', null ], [ 7, false ] ],
    [ 'object', {}, [ {}, [ 1 ] ], [ null, 'x' ] ],
] as const)(
    'validate %j accepts ProseMirror type names and rejects the rest',
    (validate, defaultValue, accepted, rejected) => {
        const spec = { default: defaultValue, validate };
        expect(() => validateAttributeSpec(spec, 'value')).not.toThrow();

        for (const value of accepted) {
            expect(() => validateAttribute(value, spec, 'value')).not.toThrow();
        }

        for (const value of rejected) {
            expect(() => validateAttribute(value, spec, 'value')).toThrow(
                new RegExp(`value'.*expected ${validate.replace('|', '\\|')}`)
            );
        }
    }
);

test.each([
    '',
    'array',
    'undefined',
    'integer',
    'number|',
    '|number',
    'number | null',
    'Number',
    [ 'number' ],
    true,
])('rejects malformed validate %j', validate => {
    expect(() => validateAttributeSpec({ validate } as never, 'value')).toThrow(/value.*validate/);
});

test.each([
    { default: null, validate: 'number' },
    { default: '7', validate: 'number|null' },
    { default: 1, validate: 'number', enum: [ 1, 2, null ] },
])('rejects a default or enum outside validate %j', spec => {
    expect(() => validateAttributeSpec(spec, 'value')).toThrow(/value/);
});
