import './helpers/NativeEditorBridgeV2Fixture';
import {
    HUGE_U64_DECIMAL,
    MOCK_ATOMIC_RENDER_SNAPSHOT,
    MOCK_ATOMIC_RENDER_STATE,
    okRecord,
    mockNativeModule,
    createHandle,
    compileTypeScriptContractFixture,
    expectNonRetryable,
    catchRejectedNativeRecord,
    catchThrown,
} from './helpers/NativeEditorBridgeV2Fixture';

const INLINE_NODE_START_EDGE_TEXT = '\uFFFC\u2068\u2060';
const INLINE_NODE_END_EDGE_TEXT = '\u2060\u2069\uFFFC';
const INLINE_NODE_START_INDEX = 2;
const INLINE_NODE_END_INDEX = 4;
const INLINE_NODE_START = {
    type: 'inlineNodeStart',
    nodeType: 'tag',
    docPos: 3,
    attrs: { id: 7 },
    text: INLINE_NODE_START_EDGE_TEXT,
};
const INLINE_NODE_END = { type: 'inlineNodeEnd', text: INLINE_NODE_END_EDGE_TEXT };
const INLINE_NODE_BLOCK = [
    { type: 'blockStart', nodeType: 'paragraph', depth: 0 },
    { type: 'textRun', text: 'ab', marks: [] },
    INLINE_NODE_START,
    { type: 'textRun', text: 'xy', marks: [] },
    INLINE_NODE_END,
    { type: 'textRun', text: 'cd', marks: [] },
    { type: 'blockEnd' },
];

describe('NativeEditorBridge v2', () => {
    describe('atomic render snapshots', () => {
        it('returns one deeply frozen typed snapshot with exact revisions and state', () => {
            const handle = createHandle();
            const snapshot = handle.bridge.renderUpdate();

            expect(snapshot).toEqual(MOCK_ATOMIC_RENDER_SNAPSHOT);
            expect(snapshot.documentVersion).toBe(HUGE_U64_DECIMAL);
            expect(snapshot.stateRevision).toBe('3');
            expect(snapshot.scalarLength).toBe(11);
            expect(Object.isFrozen(snapshot)).toBe(true);
            expect(Object.isFrozen(snapshot.renderBlocks)).toBe(true);
            expect(Object.isFrozen(snapshot.renderBlocks[0])).toBe(true);
            expect(Object.isFrozen(snapshot.selection)).toBe(true);
            expect(Object.isFrozen(snapshot.activeState.marks)).toBe(true);
        });

        it('accepts table references without a pool from native frames', () => {
            const handle = createHandle();
            const reference = { type: 'table', tableId: 'y17-42' };
            const full = {
                ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                renderBlocks: [[reference]],
            };
            mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(
                okRecord(JSON.stringify(full)),
            );
            expect(handle.bridge.renderUpdate()).toEqual(full);
            const patch = {
                ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                renderBlocks: null,
                renderPatch: {
                    baseDocumentVersion: '1',
                    startIndex: 0,
                    deleteCount: 1,
                    renderBlocks: [[reference]],
                },
            };
            mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(
                okRecord(JSON.stringify(patch)),
            );
            expect(handle.bridge.renderUpdate()).toEqual(patch);
        });

        it('a JS render snapshot carries no table payload', () => {
            const handle = createHandle();
            const snapshot = handle.bridge.renderUpdate();
            for (const key of [
                'tableAttributes',
                'tableRecords',
                'tableInputMappings',
            ]) {
                expect(snapshot).not.toHaveProperty(key);
                mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(
                    okRecord(
                        JSON.stringify({
                            ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                            [key]: {},
                        }),
                    ),
                );
                expect(() => handle.bridge.renderUpdate()).toThrow();
            }
        });

        it('requires a table identity in typed render elements', () => {
            const diagnostics = compileTypeScriptContractFixture(`
                import type { RenderElement } from '../NativeEditorTypes';
                const table: RenderElement = { type: 'table' };
            `);
            expect(diagnostics).toContain('tableId');
            expect(
                compileTypeScriptContractFixture(`
                import type { RenderElement } from '../NativeEditorTypes';
                const table: RenderElement = { type: 'table', tableId: 'y17-42' };
                const prose: RenderElement = { type: 'textRun', text: 'text', marks: [] };
            `),
            ).toBe('');
        });

        it('returns one deeply frozen render state carrying only void blocks beside the snapshot state', () => {
            const handle = createHandle();
            const state = handle.bridge.renderState();

            expect(state).toEqual(MOCK_ATOMIC_RENDER_STATE);
            expect(state).not.toHaveProperty('renderBlocks');
            expect(state).not.toHaveProperty('renderPatch');
            expect(Object.isFrozen(state)).toBe(true);
            expect(Object.isFrozen(state.voidBlocks[1][0])).toBe(true);
            expect(Object.isFrozen(state.activeState.marks)).toBe(true);
        });

        it('rejects a render state whose void blocks carry other render elements or render payload keys', () => {
            const handle = createHandle();
            const invalidStates = [
                { ...MOCK_ATOMIC_RENDER_STATE, voidBlocks: MOCK_ATOMIC_RENDER_SNAPSHOT.renderBlocks },
                { ...MOCK_ATOMIC_RENDER_STATE, renderBlocks: MOCK_ATOMIC_RENDER_SNAPSHOT.renderBlocks },
                { ...MOCK_ATOMIC_RENDER_STATE, renderPatch: null },
                { ...MOCK_ATOMIC_RENDER_STATE, voidBlocks: null },
                { ...MOCK_ATOMIC_RENDER_STATE, stateRevision: undefined },
            ];

            for (const invalid of invalidStates) {
                mockNativeModule.editorV2RenderState.mockReturnValueOnce(
                    okRecord(JSON.stringify(invalid))
                );

                expectNonRetryable(
                    catchRejectedNativeRecord(() => handle.bridge.renderState()),
                    'FFI_RESULT_INVALID'
                );
            }
        });

        it('validates and forwards the render state mirror exactly like the render update', () => {
            const handle = createHandle();
            handle.bridge.renderState({ anchor: 2, head: 5 });

            expect(mockNativeModule.editorV2RenderState).toHaveBeenLastCalledWith(
                handle.editorId,
                2,
                5
            );

            const halfMirror = { anchor: 2 } as unknown as { anchor: number; head: number };
            const stateError = catchThrown(() => handle.bridge.renderState(halfMirror)) as Error;
            const updateError = catchThrown(() => handle.bridge.renderUpdate(halfMirror)) as Error;

            expect(stateError).toBeInstanceOf(Error);
            expect({ name: stateError.name, message: stateError.message }).toEqual({
                name: updateError.name,
                message: updateError.message,
            });
            expect(mockNativeModule.editorV2RenderState).toHaveBeenCalledTimes(1);
        });

        it('passes an exact optional mirror while retaining the atomic result shape', () => {
            const handle = createHandle();
            handle.bridge.renderUpdate({ anchor: 2, head: 5 });

            expect(mockNativeModule.editorV2RenderUpdate).toHaveBeenLastCalledWith(
                handle.editorId,
                2,
                5
            );
        });

        it('accepts JSON-safe custom attributes on nested render marks', () => {
            const expected = {
                ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                renderBlocks: [
                    [
                        {
                            type: 'textRun',
                            text: 'linked text',
                            marks: [
                                {
                                    type: 'link',
                                    href: 'https://example.test',
                                    metadata: { source: 'test', offsets: [ 0, 11, null ] },
                                },
                            ],
                        },
                    ],
                ],
            };

            const handle = createHandle();

            mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(
                okRecord(JSON.stringify(expected))
            );

            expect(handle.bridge.renderUpdate()).toEqual(expected);
        });

        it('accepts an optional string atomId on voidBlock', () => {
            const expected = {
                ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                renderBlocks: [
                    [
                        {
                            type: 'voidBlock',
                            nodeType: 'counterCard',
                            docPos: 1,
                            atomId: 'y1-2',
                        },
                    ],
                ],
            };

            const handle = createHandle();

            mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(
                okRecord(JSON.stringify(expected))
            );

            expect(handle.bridge.renderUpdate()).toEqual(expected);
        });

        it('requires the native render base revision on incremental snapshots', () => {
            const expected = {
                ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                renderBlocks: null,
                renderPatch: {
                    baseDocumentVersion: '4',
                    startIndex: 0,
                    deleteCount: 1,
                    renderBlocks: MOCK_ATOMIC_RENDER_SNAPSHOT.renderBlocks,
                },
            };

            const handle = createHandle();

            mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(
                okRecord(JSON.stringify(expected))
            );

            expect(handle.bridge.renderUpdate()).toEqual(expected);

            const missingBase = {
                ...expected,
                renderPatch: { ...expected.renderPatch, baseDocumentVersion: undefined },
            };

            delete (missingBase.renderPatch as { baseDocumentVersion?: string })
                .baseDocumentVersion;

            mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(
                okRecord(JSON.stringify(missingBase))
            );

            expectNonRetryable(
                catchRejectedNativeRecord(() => handle.bridge.renderUpdate()),
                'FFI_RESULT_INVALID'
            );
        });

        const missingStateRevision = { ...MOCK_ATOMIC_RENDER_SNAPSHOT } as Record<string, unknown>;
        delete missingStateRevision.stateRevision;
        const missingSelection = { ...MOCK_ATOMIC_RENDER_SNAPSHOT } as Record<string, unknown>;
        delete missingSelection.selection;

        // The core emits documentIsEmpty on every render update. A payload
        // without it is a core that disagrees with this boundary, which is
        // exactly the drift that reached the device.
        const missingDocumentIsEmpty = { ...MOCK_ATOMIC_RENDER_SNAPSHOT } as Record<
            string,
            unknown
        >;

        delete missingDocumentIsEmpty.documentIsEmpty;

        it.each<[string, Record<string, unknown>]>([
            [ 'missing stateRevision', missingStateRevision ],
            [ 'missing documentIsEmpty', missingDocumentIsEmpty ],
            [
                'non-boolean documentIsEmpty',
                { ...MOCK_ATOMIC_RENDER_SNAPSHOT, documentIsEmpty: 'false' },
            ],
            [ 'numeric documentVersion', { ...MOCK_ATOMIC_RENDER_SNAPSHOT, documentVersion: 4 } ],
            [
                'out-of-range scalarLength',
                { ...MOCK_ATOMIC_RENDER_SNAPSHOT, scalarLength: 0x1_0000_0000 },
            ],
            [ 'missing selection', missingSelection ],
            [
                'malformed historyState',
                {
                    ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                    historyState: { canUndo: 1, canRedo: false },
                },
            ],
            [
                'malformed renderBlocks',
                { ...MOCK_ATOMIC_RENDER_SNAPSHOT, renderBlocks: [ [ { type: 'surprise' } ] ] },
            ],
            [
                'numeric voidBlock atomId',
                {
                    ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                    renderBlocks: [
                        [
                            {
                                type: 'voidBlock',
                                nodeType: 'counterCard',
                                docPos: 1,
                                atomId: 7,
                            },
                        ],
                    ],
                },
            ],
            [
                'voidInline atomId',
                {
                    ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                    renderBlocks: [
                        [
                            {
                                type: 'voidInline',
                                nodeType: 'hardBreak',
                                docPos: 1,
                                atomId: 'y1-2',
                            },
                        ],
                    ],
                },
            ],
            [
                'unexpected nested render element field',
                {
                    ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                    renderBlocks: [
                        [ { type: 'blockStart', nodeType: 'paragraph', depth: 0, extra: true } ],
                    ],
                },
            ],
            [
                'nested mark without a required type',
                {
                    ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                    renderBlocks: [
                        [
                            {
                                type: 'textRun',
                                text: 'text',
                                marks: [ { href: 'https://example.test' } ],
                            },
                        ],
                    ],
                },
            ],
            [
                'nested mark with a non-string type',
                {
                    ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                    renderBlocks: [ [ { type: 'textRun', text: 'text', marks: [ { type: 1 } ] } ] ],
                },
            ],
            [
                'mention theme with an unknown field',
                {
                    ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                    renderBlocks: [
                        [
                            {
                                type: 'opaqueInlineAtom',
                                nodeType: 'mention',
                                label: 'Alice',
                                docPos: 1,
                                mentionTheme: { extra: true },
                            },
                        ],
                    ],
                },
            ],
            [
                'mention theme with a non-string color',
                {
                    ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                    renderBlocks: [
                        [
                            {
                                type: 'opaqueInlineAtom',
                                nodeType: 'mention',
                                label: 'Alice',
                                docPos: 1,
                                mentionTheme: { textColor: 1 },
                            },
                        ],
                    ],
                },
            ],
            [
                'mention theme with a non-numeric border width',
                {
                    ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                    renderBlocks: [
                        [
                            {
                                type: 'opaqueInlineAtom',
                                nodeType: 'mention',
                                label: 'Alice',
                                docPos: 1,
                                mentionTheme: { borderWidth: '1' },
                            },
                        ],
                    ],
                },
            ],
            [
                'mention theme with an unsupported font weight',
                {
                    ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                    renderBlocks: [
                        [
                            {
                                type: 'opaqueInlineAtom',
                                nodeType: 'mention',
                                label: 'Alice',
                                docPos: 1,
                                mentionTheme: { fontWeight: 'semibold' },
                            },
                        ],
                    ],
                },
            ],
            [
                'mention theme with null in an optional field',
                {
                    ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                    renderBlocks: [
                        [
                            {
                                type: 'opaqueInlineAtom',
                                nodeType: 'mention',
                                label: 'Alice',
                                docPos: 1,
                                mentionTheme: { suggestions: { borderRadius: null } },
                            },
                        ],
                    ],
                },
            ],
            [ 'unknown top-level field', { ...MOCK_ATOMIC_RENDER_SNAPSHOT, unexpected: true } ],
        ])('rejects %s', (_name, malformed) => {
            const handle = createHandle();

            mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(
                okRecord(JSON.stringify(malformed))
            );

            expectNonRetryable(
                catchRejectedNativeRecord(() => handle.bridge.renderUpdate()),
                'FFI_RESULT_INVALID'
            );
        });

        it('accepts an inserted mention atom carrying its node attrs', () => {
            const handle = createHandle();

            // Rust emits `attrs` on every void/opaque element, so a document
            // holding a mention must normalize rather than poison every read.
            mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(
                okRecord(
                    JSON.stringify({
                        ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                        renderBlocks: [
                            [
                                { depth: 0, nodeType: 'paragraph', type: 'blockStart' },
                                {
                                    type: 'opaqueInlineAtom',
                                    nodeType: 'mention',
                                    label: '@Alice Chen',
                                    docPos: 1,
                                    attrs: {
                                        id: 'user-alice',
                                        label: 'Alice Chen',
                                        mentionSuggestionChar: '@',
                                        type: 'user',
                                        mentionTheme: {
                                            node: { textColor: '#336EC1' },
                                            suggestions: { option: { textColor: '#336EC1' } },
                                        },
                                    },
                                    mentionTheme: {
                                        node: { textColor: '#336EC1' },
                                        suggestions: { option: { textColor: '#336EC1' } },
                                    },
                                },
                                { type: 'blockEnd' },
                            ],
                        ],
                    })
                )
            );

            const update = handle.bridge.renderUpdate();

            expect(update.renderBlocks?.[0]?.[1]).toEqual(
                expect.objectContaining({ type: 'opaqueInlineAtom', nodeType: 'mention' })
            );
        });

        it('accepts an opaque block atom carrying its node attrs', () => {
            const handle = createHandle();

            mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(
                okRecord(
                    JSON.stringify({
                        ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                        renderBlocks: [
                            [
                                {
                                    type: 'opaqueBlockAtom',
                                    nodeType: 'customBlock',
                                    label: 'custom',
                                    docPos: 1,
                                    attrs: { id: 'block-1' },
                                },
                            ],
                        ],
                    })
                )
            );

            expect(() => handle.bridge.renderUpdate()).not.toThrow();
        });

        it('accepts inline node start and end elements', () => {
            const handle = createHandle();
            const renderBlocks = [[...INLINE_NODE_BLOCK]];

            mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(
                okRecord(
                    JSON.stringify({
                        ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                        renderBlocks,
                    })
                )
            );

            expect(handle.bridge.renderUpdate().renderBlocks).toEqual(renderBlocks);
        });

        const { text: _startText, ...INLINE_NODE_START_WITHOUT_TEXT } = INLINE_NODE_START;
        const { text: _endText, ...INLINE_NODE_END_WITHOUT_TEXT } = INLINE_NODE_END;

        it.each([
            ['start without text', INLINE_NODE_START_INDEX, INLINE_NODE_START_WITHOUT_TEXT],
            [
                'start with negative docPos',
                INLINE_NODE_START_INDEX,
                { ...INLINE_NODE_START, docPos: -1 },
            ],
            [
                'start with array attrs',
                INLINE_NODE_START_INDEX,
                { ...INLINE_NODE_START, attrs: [] },
            ],
            [
                'start with extra label key',
                INLINE_NODE_START_INDEX,
                { ...INLINE_NODE_START, label: 'tag' },
            ],
            [
                'end with extra nodeType key',
                INLINE_NODE_END_INDEX,
                { ...INLINE_NODE_END, nodeType: 'tag' },
            ],
            ['end without text', INLINE_NODE_END_INDEX, INLINE_NODE_END_WITHOUT_TEXT],
        ])('rejects malformed inline node elements: %s', (_description, index, element) => {
            const handle = createHandle();
            const block: unknown[] = [...INLINE_NODE_BLOCK];
            block[index] = element;
            mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(
                okRecord(
                    JSON.stringify({
                        ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                        renderBlocks: [block],
                    })
                )
            );

            expectNonRetryable(
                catchRejectedNativeRecord(() => handle.bridge.renderUpdate()),
                'FFI_RESULT_INVALID'
            );
        });

        it('accepts an inline node start without attrs', () => {
            const handle = createHandle();
            const { attrs: _attrs, ...startWithoutAttrs } = INLINE_NODE_START;
            const block: unknown[] = [...INLINE_NODE_BLOCK];
            block[INLINE_NODE_START_INDEX] = startWithoutAttrs;

            mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(
                okRecord(
                    JSON.stringify({
                        ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                        renderBlocks: [block],
                    })
                )
            );

            expect(handle.bridge.renderUpdate().renderBlocks).toEqual([block]);
        });

        const PARAGRAPH_START = INLINE_NODE_BLOCK[0];
        const PARAGRAPH_END = INLINE_NODE_BLOCK[INLINE_NODE_BLOCK.length - 1];
        const NODE_TEXT_RUN = { type: 'textRun', text: 'xy', marks: [] };
        const HARD_BREAK = { type: 'voidInline', nodeType: 'hardBreak', docPos: 4 };
        const MENTION_VOID = { type: 'voidInline', nodeType: 'mention', docPos: 4 };
        const MENTION_ATOM = {
            type: 'opaqueInlineAtom',
            nodeType: 'mention',
            label: '@sam',
            docPos: 4,
        };
        const INVALID_PAIRING_BLOCKS: [string, unknown[][]][] = [
            [
                'end with no open node',
                [[PARAGRAPH_START, NODE_TEXT_RUN, INLINE_NODE_END, PARAGRAPH_END]],
            ],
            [
                'start while a node is open',
                [
                    [
                        PARAGRAPH_START,
                        INLINE_NODE_START,
                        INLINE_NODE_START,
                        NODE_TEXT_RUN,
                        INLINE_NODE_END,
                        INLINE_NODE_END,
                        PARAGRAPH_END,
                    ],
                ],
            ],
            [
                'blockEnd while a node is open',
                [[PARAGRAPH_START, INLINE_NODE_START, NODE_TEXT_RUN, PARAGRAPH_END]],
            ],
            [
                'blockStart while a node is open',
                [
                    [
                        PARAGRAPH_START,
                        INLINE_NODE_START,
                        PARAGRAPH_START,
                        INLINE_NODE_END,
                        PARAGRAPH_END,
                    ],
                ],
            ],
            [
                'node left open at the end of a block and closed in the next',
                [
                    [PARAGRAPH_START, INLINE_NODE_START, NODE_TEXT_RUN],
                    [INLINE_NODE_END, PARAGRAPH_END],
                ],
            ],
            [
                'mention void inline inside a node',
                [
                    [
                        PARAGRAPH_START,
                        INLINE_NODE_START,
                        MENTION_VOID,
                        INLINE_NODE_END,
                        PARAGRAPH_END,
                    ],
                ],
            ],
            [
                'opaque inline atom inside a node',
                [
                    [
                        PARAGRAPH_START,
                        INLINE_NODE_START,
                        MENTION_ATOM,
                        INLINE_NODE_END,
                        PARAGRAPH_END,
                    ],
                ],
            ],
        ];

        it.each(INVALID_PAIRING_BLOCKS)(
            'rejects unpaired inline node elements in render blocks: %s',
            (_description, renderBlocks) => {
                const handle = createHandle();
                mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(
                    okRecord(
                        JSON.stringify({
                            ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                            renderBlocks,
                        })
                    )
                );

                expectNonRetryable(
                    catchRejectedNativeRecord(() => handle.bridge.renderUpdate()),
                    'FFI_RESULT_INVALID'
                );
            }
        );

        it.each(INVALID_PAIRING_BLOCKS)(
            'rejects unpaired inline node elements in a render patch: %s',
            (_description, renderBlocks) => {
                const handle = createHandle();
                mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(
                    okRecord(
                        JSON.stringify({
                            ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                            renderBlocks: null,
                            renderPatch: {
                                baseDocumentVersion: '1',
                                startIndex: 0,
                                deleteCount: 1,
                                renderBlocks,
                            },
                        })
                    )
                );

                expectNonRetryable(
                    catchRejectedNativeRecord(() => handle.bridge.renderUpdate()),
                    'FFI_RESULT_INVALID'
                );
            }
        );

        it('accepts text runs and hard breaks inside a node', () => {
            const handle = createHandle();
            const renderBlocks = [
                [
                    PARAGRAPH_START,
                    INLINE_NODE_START,
                    NODE_TEXT_RUN,
                    HARD_BREAK,
                    NODE_TEXT_RUN,
                    INLINE_NODE_END,
                    PARAGRAPH_END,
                ],
            ];
            mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(
                okRecord(
                    JSON.stringify({
                        ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                        renderBlocks,
                    })
                )
            );

            expect(handle.bridge.renderUpdate().renderBlocks).toEqual(renderBlocks);
        });

        it('rejects a non-finite nested render mark attribute', () => {
            const malformed = JSON.stringify({
                ...MOCK_ATOMIC_RENDER_SNAPSHOT,
                renderBlocks: [
                    [
                        {
                            type: 'textRun',
                            text: 'text',
                            marks: [ { type: 'link', score: 0 } ],
                        },
                    ],
                ],
            }).replace('"score":0', '"score":1e999');

            const handle = createHandle();
            mockNativeModule.editorV2RenderUpdate.mockReturnValueOnce(okRecord(malformed));

            expectNonRetryable(
                catchRejectedNativeRecord(() => handle.bridge.renderUpdate()),
                'FFI_RESULT_INVALID'
            );
        });

        it('type-checks atomic snapshots as deeply readonly without freezing EditorUpdate', () => {
            const diagnostics = compileTypeScriptContractFixture(`
                import type {
                    EditorUpdate,
                    NativeEditorAtomicRenderSnapshot,
                } from '../index';

                declare const snapshot: NativeEditorAtomicRenderSnapshot;

                // @ts-expect-error atomic arrays are readonly
                snapshot.renderBlocks.push([]);
                // @ts-expect-error nested atomic arrays are readonly
                snapshot.renderBlocks[0].push({ type: 'blockEnd' });
                // @ts-expect-error atomic elements are readonly
                snapshot.renderBlocks[0][0].type = 'blockEnd';
                // @ts-expect-error snapshot selection is readonly
                snapshot.selection = { type: 'all' };
                if (snapshot.selection.type === 'text') {
                    // @ts-expect-error snapshot selection fields are readonly
                    snapshot.selection.anchor = 1;
                }
                // @ts-expect-error snapshot active-state maps are readonly
                snapshot.activeState.marks.bold = true;
                // @ts-expect-error nested snapshot active-state maps are readonly
                snapshot.activeState.markAttrs.bold = {};
                // @ts-expect-error snapshot history state is readonly
                snapshot.historyState.canUndo = false;
                if (snapshot.renderPatch != null) {
                    // @ts-expect-error snapshot patch fields are readonly
                    snapshot.renderPatch.startIndex = 1;
                    // @ts-expect-error snapshot patch blocks are readonly
                    snapshot.renderPatch.renderBlocks.push([]);
                }

                const update: EditorUpdate = {
                    renderElements: [],
                    renderBlocks: [],
                    renderPatch: {
                        baseDocumentVersion: '0',
                        startIndex: 0,
                        deleteCount: 0,
                        renderBlocks: [],
                    },
                    selection: { type: 'all' },
                    activeState: {
                        marks: {},
                        markAttrs: {},
                        nodes: {},
                        commands: {},
                        allowedMarks: [],
                        insertableNodes: [],
                    },
                    historyState: { canUndo: false, canRedo: false },
                };
                update.renderElements.push({ type: 'blockEnd' });
                update.renderBlocks!.push([]);
                update.renderPatch!.renderBlocks.push([]);
                update.activeState.marks.bold = true;
                update.historyState.canUndo = true;
            `);

            expect(diagnostics).toBe('');
        });
    });
});
