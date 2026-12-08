import {
    type ListContext,
    type RenderElement,
    type RenderBlocksPatch,
    type Selection,
    type ActiveState,
    type HistoryState,
    type NativeEditorAtomicRenderSnapshot,
    type NativeEditorAtomicRenderPayload,
    type NativeEditorAtomicRenderState,
    type NativeEditorRenderStateFields,
    type DocumentJSON,
    type ContentSnapshot,
} from './NativeEditorTypes';
import { isPlainRecord } from './JsonObject';
import {
    hasOnlyOwnKeys,
    nativeEditorV2U32,
    RENDER_ELEMENT_TYPES,
    hasExactOwnKeys,
    validRenderMark,
    normalizeNativeEditorV2DecimalId,
    booleanRecord,
    stringArray,
    optionalBoolean,
    parseNativeEditorV2JsonValue,
    normalizeRevisionField,
    normalizeNativeEditorV2Bytes,
} from './NativeEditorResultNormalization';
import { isTextAlign, isTextAlignState } from './TextAlignment';
import { validEditorMentionTheme } from './EditorMentionThemeValidation';
export function validListContext(value: unknown): value is ListContext {
    if (!isPlainRecord(value)) {
        return false;
    }

    return (
        hasOnlyOwnKeys(value, [
            'ordered',
            'index',
            'total',
            'start',
            'isFirst',
            'isLast',
            'kind',
            'checked',
        ]) &&
        typeof value.ordered === 'boolean' &&
        nativeEditorV2U32(value.index) != null &&
        nativeEditorV2U32(value.total) != null &&
        nativeEditorV2U32(value.start) != null &&
        typeof value.isFirst === 'boolean' &&
        typeof value.isLast === 'boolean' &&
        (value.kind == null || typeof value.kind === 'string') &&
        (value.checked == null || typeof value.checked === 'boolean')
    );
}

function validLeafRenderElement(value: unknown): value is RenderElement {
    if (
        !isPlainRecord(value) ||
        !RENDER_ELEMENT_TYPES.has(value.type as RenderElement['type'])
    ) {
        return false;
    }

    switch (value.type) {
        case 'textRun':
            return (
                hasExactOwnKeys(value, ['type', 'text', 'marks']) &&
                typeof value.text === 'string' &&
                Array.isArray(value.marks) &&
                value.marks.every(validRenderMark)
            );
        case 'blockStart':
            return (
                hasOnlyOwnKeys(value, [
                    'type',
                    'nodeType',
                    'depth',
                    'listContext',
                    'language',
                    'textAlign',
                    'isContainer',
                ]) &&
                typeof value.nodeType === 'string' &&
                nativeEditorV2U32(value.depth) != null &&
                (value.textAlign == null || isTextAlign(value.textAlign)) &&
                (value.isContainer === undefined ||
                    typeof value.isContainer === 'boolean') &&
                (value.language === undefined ||
                    typeof value.language === 'string') &&
                (value.listContext === undefined ||
                    validListContext(value.listContext))
            );
        case 'blockEnd':
            return hasExactOwnKeys(value, ['type']);
        case 'voidInline':
            return (
                hasOnlyOwnKeys(value, [
                    'type',
                    'nodeType',
                    'docPos',
                    'attrs',
                ]) &&
                typeof value.nodeType === 'string' &&
                nativeEditorV2U32(value.docPos) != null &&
                (value.attrs === undefined || isPlainRecord(value.attrs))
            );
        case 'inlineNodeStart':
            return (
                hasOnlyOwnKeys(value, [
                    'type',
                    'nodeType',
                    'docPos',
                    'attrs',
                    'text',
                ]) &&
                typeof value.nodeType === 'string' &&
                nativeEditorV2U32(value.docPos) != null &&
                (value.attrs === undefined || isPlainRecord(value.attrs)) &&
                typeof value.text === 'string'
            );
        case 'inlineNodeEnd':
            return (
                hasExactOwnKeys(value, ['type', 'text']) &&
                typeof value.text === 'string'
            );
        case 'voidBlock':
            return (
                hasOnlyOwnKeys(value, [
                    'type',
                    'nodeType',
                    'docPos',
                    'attrs',
                    'atomId',
                ]) &&
                typeof value.nodeType === 'string' &&
                nativeEditorV2U32(value.docPos) != null &&
                (value.attrs === undefined || isPlainRecord(value.attrs)) &&
                (value.atomId === undefined || typeof value.atomId === 'string')
            );
        case 'opaqueInlineAtom':
            return (
                hasOnlyOwnKeys(value, [
                    'type',
                    'nodeType',
                    'label',
                    'docPos',
                    'attrs',
                    'mentionTheme',
                ]) &&
                typeof value.nodeType === 'string' &&
                typeof value.label === 'string' &&
                nativeEditorV2U32(value.docPos) != null &&
                (value.attrs === undefined || isPlainRecord(value.attrs)) &&
                (value.mentionTheme === undefined ||
                    validEditorMentionTheme(value.mentionTheme))
            );
        case 'opaqueBlockAtom':
            return (
                hasOnlyOwnKeys(value, [
                    'type',
                    'nodeType',
                    'label',
                    'docPos',
                    'attrs',
                ]) &&
                typeof value.nodeType === 'string' &&
                typeof value.label === 'string' &&
                nativeEditorV2U32(value.docPos) != null &&
                (value.attrs === undefined || isPlainRecord(value.attrs))
            );
    }

    return false;
}

const HARD_BREAK_NODE_TYPES: ReadonlySet<unknown> = new Set([
    'hardBreak',
    'hard_break',
]);

function isInlineNodeContentElement(element: Record<string, unknown>): boolean {
    return (
        element.type === 'textRun' ||
        (element.type === 'voidInline' &&
            HARD_BREAK_NODE_TYPES.has(element.nodeType))
    );
}

function inlineNodeOpenAfter(open: boolean, element: unknown): boolean | null {
    if (!isPlainRecord(element)) return null;
    if (element.type === 'inlineNodeStart') return open ? null : true;
    if (element.type === 'inlineNodeEnd') return open ? false : null;
    if (open && !isInlineNodeContentElement(element)) return null;
    return open;
}

function validInlineNodePairing(block: unknown[]): boolean {
    let open = false;
    for (const element of block) {
        const next = inlineNodeOpenAfter(open, element);
        if (next === null) return false;
        open = next;
    }
    return !open;
}

function validRenderBlocks(value: unknown): value is RenderElement[][] {
    return (
        Array.isArray(value) &&
        value.every(
            (block) => Array.isArray(block) && validInlineNodePairing(block),
        ) &&
        validRenderElements(value.flat())
    );
}

export function normalizeRenderBlocks(
    value: unknown,
): RenderElement[][] | null {
    return validRenderBlocks(value) ? value : null;
}

export function validRenderElement(value: unknown): value is RenderElement {
    return validRenderElements([value]);
}

const MAX_RENDER_ELEMENT_COUNT = 7_000_000;
const RENDER_DOCUMENT_POSITION_LIMIT = 0xffff_ffff;

function validRenderElements(roots: unknown[]): boolean {
    if (roots.length > MAX_RENDER_ELEMENT_COUNT) return false;
    const tableIds = new Set<string>();
    return roots.every((value) => {
        if (!isPlainRecord(value)) return false;
        if (value.type === 'table') {
            if (
                !hasExactOwnKeys(value, ['type', 'tableId']) ||
                typeof value.tableId !== 'string' ||
                tableIds.has(value.tableId)
            )
                return false;
            tableIds.add(value.tableId);
            return true;
        }
        if (!validLeafRenderElement(value)) return false;
        if (value.docPos === undefined) return true;
        const position = nativeEditorV2U32(value.docPos);
        return position !== null && position < RENDER_DOCUMENT_POSITION_LIMIT;
    });
}

export function normalizeRenderPatch(
    value: unknown,
): RenderBlocksPatch | null | undefined {
    if (value === null) {
        return null;
    }

    if (
        !isPlainRecord(value) ||
        !hasExactOwnKeys(value, [
            'baseDocumentVersion',
            'startIndex',
            'deleteCount',
            'renderBlocks',
        ])
    ) {
        return undefined;
    }

    if (!validRenderBlocks(value.renderBlocks)) return undefined;
    const renderBlocks = value.renderBlocks;
    const baseDocumentVersion = normalizeNativeEditorV2DecimalId(
        value.baseDocumentVersion,
    );
    const startIndex = nativeEditorV2U32(value.startIndex);
    const deleteCount = nativeEditorV2U32(value.deleteCount);

    if (
        renderBlocks == null ||
        baseDocumentVersion == null ||
        startIndex == null ||
        deleteCount == null
    ) {
        return undefined;
    }

    return { baseDocumentVersion, startIndex, deleteCount, renderBlocks };
}

export function normalizeRenderSelection(value: unknown): Selection | null {
    if (!isPlainRecord(value)) {
        return null;
    }

    if (value.type === 'all') {
        return hasExactOwnKeys(value, ['type']) ? { type: 'all' } : null;
    }

    if (value.type === 'text') {
        if (
            !hasExactOwnKeys(value, [
                'type',
                'anchor',
                'head',
                'anchorScalar',
                'headScalar',
            ])
        ) {
            return null;
        }

        const anchor = nativeEditorV2U32(value.anchor);
        const head = nativeEditorV2U32(value.head);
        const anchorScalar = nativeEditorV2U32(value.anchorScalar);
        const headScalar = nativeEditorV2U32(value.headScalar);

        if (
            anchor == null ||
            head == null ||
            anchorScalar == null ||
            headScalar == null
        ) {
            return null;
        }

        return {
            type: 'text',
            anchor,
            head,
            anchorScalar,
            headScalar,
        };
    }

    if (value.type === 'cell') {
        if (!hasExactOwnKeys(value, ['type', 'anchorCell', 'headCell'])) {
            return null;
        }

        const anchorCell = nativeEditorV2U32(value.anchorCell);
        const headCell = nativeEditorV2U32(value.headCell);

        if (anchorCell == null || headCell == null) {
            return null;
        }

        return { type: 'cell', anchorCell, headCell };
    }

    if (value.type === 'node') {
        if (!hasOnlyOwnKeys(value, ['type', 'pos', 'posScalar', 'endScalar'])) {
            return null;
        }

        const pos = nativeEditorV2U32(value.pos);
        const posScalar = nativeEditorV2U32(value.posScalar);

        if (pos == null || posScalar == null) {
            return null;
        }

        if (Object.prototype.hasOwnProperty.call(value, 'endScalar')) {
            const endScalar = nativeEditorV2U32(value.endScalar);
            if (endScalar == null || endScalar < posScalar) {
                return null;
            }
            return { type: 'node', pos, posScalar, endScalar };
        }

        return { type: 'node', pos, posScalar };
    }

    return null;
}

export function normalizeRenderActiveState(value: unknown): ActiveState | null {
    if (!isPlainRecord(value)) {
        return null;
    }

    if (
        !hasOnlyOwnKeys(value, [
            'textAlign',
            'marks',
            'markAttrs',
            'nodes',
            'commands',
            'allowedMarks',
            'insertableNodes',
        ]) ||
        (value.textAlign !== undefined && !isTextAlignState(value.textAlign)) ||
        !booleanRecord(value.marks) ||
        !isPlainRecord(value.markAttrs) ||
        !Object.values(value.markAttrs).every(isPlainRecord) ||
        !booleanRecord(value.nodes) ||
        !booleanRecord(value.commands) ||
        !stringArray(value.allowedMarks) ||
        !stringArray(value.insertableNodes)
    ) {
        return null;
    }

    return {
        textAlign: value.textAlign ?? null,
        marks: value.marks,
        markAttrs: value.markAttrs as ActiveState['markAttrs'],
        nodes: value.nodes,
        commands: value.commands,
        allowedMarks: value.allowedMarks,
        insertableNodes: value.insertableNodes,
    };
}

export function normalizeRenderHistoryState(
    value: unknown,
): HistoryState | null {
    if (
        !isPlainRecord(value) ||
        !hasExactOwnKeys(value, ['canUndo', 'canRedo'])
    ) {
        return null;
    }

    const canUndo = optionalBoolean(value.canUndo);
    const canRedo = optionalBoolean(value.canRedo);

    return canUndo == null || canRedo == null ? null : { canUndo, canRedo };
}

export function deepFreezeV2Value<T>(value: T): T {
    if (value != null && typeof value === 'object' && !Object.isFrozen(value)) {
        for (const child of Object.values(value as Record<string, unknown>)) {
            deepFreezeV2Value(child);
        }

        Object.freeze(value);
    }

    return value;
}

const RENDER_STATE_FIELD_KEYS = [
    'selection',
    'activeState',
    'historyState',
    'documentVersion',
    'stateRevision',
    'scalarLength',
    'documentIsEmpty',
] as const;

function normalizeRenderStateFields(
    parsed: Record<string, unknown>,
): NativeEditorRenderStateFields | null {
    const selection = normalizeRenderSelection(parsed.selection);
    const activeState = normalizeRenderActiveState(parsed.activeState);
    const historyState = normalizeRenderHistoryState(parsed.historyState);
    const documentVersion = normalizeRevisionField(parsed, 'documentVersion');
    const stateRevision = normalizeRevisionField(parsed, 'stateRevision');
    const scalarLength = nativeEditorV2U32(parsed.scalarLength);
    const documentIsEmpty = parsed.documentIsEmpty;

    if (
        selection == null ||
        activeState == null ||
        historyState == null ||
        documentVersion == null ||
        stateRevision == null ||
        scalarLength == null ||
        typeof documentIsEmpty !== 'boolean'
    ) {
        return null;
    }

    return {
        selection,
        activeState,
        historyState,
        documentVersion,
        stateRevision,
        scalarLength,
        documentIsEmpty,
    };
}

/** Validate and freeze the one complete render/state snapshot. */
export function normalizeNativeEditorV2RenderUpdateValue(
    value: unknown,
): NativeEditorAtomicRenderSnapshot | null {
    const parsed = parseNativeEditorV2JsonValue(value);

    if (
        !isPlainRecord(parsed) ||
        !hasExactOwnKeys(parsed, ['renderBlocks', 'renderPatch', ...RENDER_STATE_FIELD_KEYS])
    ) {
        return null;
    }

    const renderBlocks =
        parsed.renderBlocks === null
            ? null
            : normalizeRenderBlocks(parsed.renderBlocks);
    const renderPatch = normalizeRenderPatch(parsed.renderPatch);
    const state = normalizeRenderStateFields(parsed);

    if (renderPatch === undefined || state == null) {
        return null;
    }

    let renderPayload: NativeEditorAtomicRenderPayload;

    if (renderBlocks == null) {
        if (parsed.renderBlocks !== null || renderPatch == null) {
            return null;
        }

        renderPayload = { renderBlocks: null, renderPatch };
    } else {
        if (renderPatch !== null) {
            return null;
        }

        renderPayload = { renderBlocks, renderPatch: null };
    }

    return deepFreezeV2Value({ ...renderPayload, ...state });
}

export function normalizeNativeEditorV2RenderStateValue(
    value: unknown,
): NativeEditorAtomicRenderState | null {
    const parsed = parseNativeEditorV2JsonValue(value);

    if (
        !isPlainRecord(parsed) ||
        !hasExactOwnKeys(parsed, ['voidBlocks', ...RENDER_STATE_FIELD_KEYS])
    ) {
        return null;
    }

    const voidBlocks = normalizeRenderBlocks(parsed.voidBlocks);
    const state = normalizeRenderStateFields(parsed);

    if (
        voidBlocks == null ||
        !voidBlocks.every(block => block.every(element => element.type === 'voidBlock')) ||
        state == null
    ) {
        return null;
    }

    return deepFreezeV2Value({ voidBlocks, ...state });
}

export function normalizeNativeEditorV2DocumentJsonValue(
    value: unknown,
): DocumentJSON | null {
    const parsed = parseNativeEditorV2JsonValue(value);

    return isPlainRecord(parsed) ? parsed : null;
}

export function normalizeNativeEditorV2ContentSnapshotValue(
    value: unknown,
): ContentSnapshot | null {
    const parsed = parseNativeEditorV2JsonValue(value);

    if (
        !isPlainRecord(parsed) ||
        typeof parsed.html !== 'string' ||
        !isPlainRecord(parsed.json)
    ) {
        return null;
    }

    return { html: parsed.html, json: parsed.json };
}

export interface NativeEditorSnapshotExport {
    metadataJson: string;
    encodedState: Uint8Array;
}

/** The snapshot export record arrives as direct fields (JSON + bytes), not a JSON string. */
export function normalizeNativeEditorV2SnapshotExportValue(
    value: unknown,
): NativeEditorSnapshotExport | null {
    if (!isPlainRecord(value) || typeof value.metadataJson !== 'string') {
        return null;
    }

    const encodedState = normalizeNativeEditorV2Bytes(value.encodedState);

    if (encodedState == null) {
        return null;
    }

    return { metadataJson: value.metadataJson, encodedState };
}

export function normalizeNativeEditorV2CreateValue(
    value: unknown,
): { editorId: string } | null {
    const parsed = parseNativeEditorV2JsonValue(value);

    if (!isPlainRecord(parsed)) {
        return null;
    }

    const editorId = normalizeNativeEditorV2DecimalId(parsed.editorId);

    return editorId == null ? null : { editorId };
}
