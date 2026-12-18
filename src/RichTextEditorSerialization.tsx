import { Image } from 'react-native';
import type {
    EditorToolbarButtonStyle,
    EditorToolbarIcon,
    EditorToolbarItemPlacement,
    EditorToolbarLeafItem,
} from './EditorToolbarTypes';
import { activeTextColor, resolveTextColorSwatches, textColorItemKey } from './TextColor';
import { TEXT_STYLE_MARK_NAME } from './schemaPresets';
import { isTextAlignState } from './TextAlignment';
import { NativeEditorErrorBase, NativeEditorOperationError } from './NativeEditorBoundaryError';
import { type EditorMentionTheme } from './EditorTheme';
import {
    normalizeNativeEditorV2DecimalId,
    normalizeNativeEditorV2RenderUpdateValue,
    requireNativeEditorV2U32,
    type ActiveState,
    type NativeEditorAtomicRenderSnapshot,
    type ReadonlyActiveState,
    type Selection,
} from './NativeEditorBridge';
import { nativeEditorV2U32, normalizeNativeEditorResolvedSelectionFrame } from './NativeEditorResultNormalization';
import { normalizeRenderSelection } from './NativeEditorRenderNormalization';
import { atomSelected, type AtomInstance } from './atomInstances';
import { type EditorToolbarFrame, type EditorToolbarGroupChildItem, type EditorToolbarItem } from './EditorToolbar';
import { IMAGE_NODE_NAME } from './schemas';
import { useRef } from 'react';
import {
    type RichTextEditorProps,
    type RemoteSelectionDecoration,
    type RichTextEditorCaretRect,
} from './RichTextEditorTypes';

export function externalCompositionErrorPayload(error: unknown): unknown {
    return error instanceof NativeEditorErrorBase ? error.error : error;
}

export const LINK_TOOLBAR_ACTION_KEY = '__native-editor-link__';

export const IMAGE_TOOLBAR_ACTION_KEY = '__native-editor-image__';

export const TEXT_COLOR_TOOLBAR_ACTION_KEY = '__native-editor-text-color__';

export let nextNativeEditorToolbarFrameOwnerId = 1;

export function mergeMentionSuggestionTheme(
    baseTheme: EditorMentionTheme | undefined,
    resolvedTheme: EditorMentionTheme | undefined
): EditorMentionTheme | undefined {
    if (baseTheme == null) {
        return resolvedTheme;
    }

    if (resolvedTheme == null) {
        return baseTheme;
    }

    return {
        node: { ...baseTheme.node, ...resolvedTheme.node },
        suggestions: {
            ...baseTheme.suggestions,
            ...resolvedTheme.suggestions,
            option: { ...baseTheme.suggestions?.option, ...resolvedTheme.suggestions?.option },
        },
    };
}

export function allocateToolbarFrameOwnerId(): number {
    const ownerId = nextNativeEditorToolbarFrameOwnerId;
    nextNativeEditorToolbarFrameOwnerId += 1;

    return ownerId;
}

export const EMPTY_ACTIVE_STATE: ActiveState = {
    textAlign: null,
    marks: {},
    markAttrs: {},
    nodes: {},
    commands: {},
    allowedMarks: [],
    insertableNodes: [],
};

export type AtomRenderBlocks = NonNullable<NativeEditorAtomicRenderSnapshot['renderBlocks']>;

export interface AtomRenderState {
    blocks: AtomRenderBlocks;
    instanceBlocks: ReadonlyArray<ReadonlyArray<AtomInstance>>;
    instances: AtomInstance[];
    documentVersion: string | null;
    hasOnlyStableAtomKeys: boolean;
}

export function serializeRenderNotice(
    snapshot: Pick<NativeEditorAtomicRenderSnapshot, 'documentVersion' | 'stateRevision'>
): string {
    return JSON.stringify({
        documentVersion: snapshot.documentVersion,
        stateRevision: snapshot.stateRevision,
    });
}

export function selectedAtomKeys(
    selection: Selection,
    instances: readonly AtomInstance[]
): Set<string> {
    return new Set(
        instances
            .filter(instance => atomSelected(selection, instance.docPos))
            .map(({ key }) => key)
    );
}

export function equalStringSets(left: ReadonlySet<string>, right: ReadonlySet<string>): boolean {
    return left.size === right.size && [ ...left ].every(value => right.has(value));
}

export function equalAtomInstances(
    left: readonly AtomInstance[],
    right: readonly AtomInstance[]
): boolean {
    return (
        left.length === right.length &&
        left.every(
            (instance, index) =>
                instance.key === right[index]?.key &&
                instance.nodeType === right[index]?.nodeType &&
                instance.docPos === right[index]?.docPos &&
                stringifyCachedJson(instance.attrs) === stringifyCachedJson(right[index]?.attrs)
        )
    );
}

export function isRecord(value: unknown): value is Record<string, unknown> {
    return value != null && typeof value === 'object' && !Array.isArray(value);
}

export function parseSelectionFromUpdate(value: unknown): Selection | null {
    if (!isRecord(value)) {
        return null;
    }

    if ((value.type === 'text' && ('anchorScalar' in value || 'headScalar' in value)) ||
        (value.type === 'node' && 'posScalar' in value)) {
        return normalizeRenderSelection(value);
    }

    if (value.type === 'all') {
        return { type: 'all' };
    }

    if (value.type === 'node' && typeof value.pos === 'number') {
        return { type: 'node', pos: value.pos };
    }

    if (
        value.type === 'text' &&
        typeof value.anchor === 'number' &&
        typeof value.head === 'number'
    ) {
        return { type: 'text', anchor: value.anchor, head: value.head };
    }

    if (value.type === 'cell') {
        const anchorCell = nativeEditorV2U32(value.anchorCell);
        const headCell = nativeEditorV2U32(value.headCell);

        return anchorCell == null || headCell == null ? null : { type: 'cell', anchorCell, headCell };
    }

    return null;
}

export function publicSelection(selection: Selection): Selection {
    const { anchorScalar: _anchorScalar, headScalar: _headScalar, posScalar: _posScalar, endScalar: _endScalar, ...visible } = selection;

    return visible;
}

export function stringArray(value: unknown): string[] {
    return Array.isArray(value)
        ? value.filter((item): item is string => typeof item === 'string')
        : [];
}

export function booleanMap(value: unknown): Record<string, boolean> {
    if (!isRecord(value)) {
        return {};
    }

    const result: Record<string, boolean> = {};

    for (const key of Object.keys(value)) {
        if (typeof value[key] === 'boolean') {
            result[key] = value[key];
        }
    }

    return result;
}

export function parseActiveStateFromUpdate(value: unknown): ActiveState | null {
    if (!isRecord(value)) {
        return null;
    }

    return {
        textAlign: isTextAlignState(value.textAlign) ? value.textAlign : null,
        marks: booleanMap(value.marks),
        markAttrs: isRecord(value.markAttrs)
            ? (value.markAttrs as Record<string, Record<string, unknown>>)
            : {},
        nodes: booleanMap(value.nodes),
        commands: booleanMap(value.commands),
        allowedMarks: stringArray(value.allowedMarks),
        insertableNodes: stringArray(value.insertableNodes),
    };
}

export function isRevisionMismatchError(error: unknown): boolean {
    return error instanceof NativeEditorOperationError && error.code === 'REVISION_MISMATCH';
}

export function isPositionInvalidError(error: unknown): boolean {
    return error instanceof NativeEditorOperationError && error.code === 'POSITION_INVALID';
}

export interface NativeCommitPayload {
    editorId: string;
    documentRevision: string;
    updateJson: string;
}

export interface AcceptedNativeCommit {
    documentRevision: string;
    snapshot: NativeEditorAtomicRenderSnapshot;
}

/**
 * Native commits are a transport boundary, not a best-effort view hint. The
 * payload must be a complete atomic snapshot paired with the same canonical
 * revision that native says it committed.
 */
export function acceptNativeCommitPayload(
    payload: NativeCommitPayload,
    boundEditorId: string,
    lastAcceptedRevision: string | null
): AcceptedNativeCommit | null {
    const canonicalBoundEditorId = normalizeNativeEditorV2DecimalId(boundEditorId);
    const canonicalEditorId = normalizeNativeEditorV2DecimalId(payload.editorId);
    const canonicalRevision = normalizeNativeEditorV2DecimalId(payload.documentRevision);

    if (
        canonicalBoundEditorId == null ||
        canonicalBoundEditorId !== boundEditorId ||
        canonicalEditorId == null ||
        canonicalEditorId !== payload.editorId ||
        canonicalEditorId !== boundEditorId ||
        canonicalRevision == null ||
        canonicalRevision !== payload.documentRevision
    ) {
        return null;
    }

    const snapshot = normalizeNativeEditorV2RenderUpdateValue(payload.updateJson);

    if (snapshot == null || snapshot.documentVersion !== canonicalRevision) {
        return null;
    }

    if (lastAcceptedRevision != null && BigInt(canonicalRevision) <= BigInt(lastAcceptedRevision)) {
        return null;
    }

    return { documentRevision: canonicalRevision, snapshot };
}

function mapToolbarIconForNative(icon: EditorToolbarIcon): EditorToolbarIcon {
    if (icon.type !== 'image') return icon;
    const source = Image.resolveAssetSource(icon.source);
    return source?.uri ? { ...icon, source } : { type: 'glyph', text: icon.fallbackText ?? '?' };
}

export function mapToolbarChildForNative(
    item: EditorToolbarGroupChildItem,
    activeState: ReadonlyActiveState,
    editable: boolean,
    onRequestLink?: RichTextEditorProps['onRequestLink'],
    onRequestImage?: RichTextEditorProps['onRequestImage']
): EditorToolbarGroupChildItem {
    const icon = mapToolbarIconForNative(item.icon);
    if (item.type === 'link') {
        return {
            type: 'action',
            key: LINK_TOOLBAR_ACTION_KEY,
            label: item.label,
            icon,
            buttonStyle: item.buttonStyle,
            placement: item.placement,
            isActive: activeState.marks.link === true,
            isDisabled: !editable || !onRequestLink || !activeState.allowedMarks.includes('link'),
        };
    }

    if (item.type === 'image') {
        return {
            type: 'action',
            key: IMAGE_TOOLBAR_ACTION_KEY,
            label: item.label,
            icon,
            buttonStyle: item.buttonStyle,
            placement: item.placement,
            isActive: false,
            isDisabled:
                !editable ||
                !onRequestImage ||
                !activeState.insertableNodes.includes(IMAGE_NODE_NAME),
        };
    }

    return icon === item.icon ? item : { ...item, icon };
}

type TextColorToolbarItem = Extract<EditorToolbarLeafItem, { type: 'textColor' }>;

interface NativeToolbarTextColorSwatch {
    type: 'textColor';
    color: string | null;
    label: string;
}

interface NativeToolbarPaletteGroup {
    type: 'group';
    key: string;
    label: string;
    icon: EditorToolbarIcon;
    presentation: 'menu';
    disclosure: 'none';
    menuLayout: 'palette';
    placement?: EditorToolbarItemPlacement;
    buttonStyle?: EditorToolbarButtonStyle;
    items: NativeToolbarTextColorSwatch[];
}

export type NativeSerializedToolbarItem = EditorToolbarItem | NativeToolbarPaletteGroup;

function mapTextColorItemForNative(
    item: TextColorToolbarItem,
    index: number,
    activeState: ReadonlyActiveState,
    editable: boolean,
    onRequestTextColor?: RichTextEditorProps['onRequestTextColor']
): NativeSerializedToolbarItem {
    const icon = mapToolbarIconForNative(item.icon);

    const swatches = onRequestTextColor
        ? []
        : resolveTextColorSwatches(item.colors, item.defaultLabel);

    if (swatches.length === 0) {
        return {
            type: 'action',
            key: TEXT_COLOR_TOOLBAR_ACTION_KEY,
            label: item.label,
            icon,
            buttonStyle: item.buttonStyle,
            placement: item.placement,
            isActive: onRequestTextColor != null && activeTextColor(activeState) != null,
            isDisabled:
                !onRequestTextColor ||
                !editable ||
                !activeState.allowedMarks.includes(TEXT_STYLE_MARK_NAME),
        };
    }

    return {
        type: 'group',
        key: textColorItemKey(item.key, index),
        label: item.label,
        icon,
        presentation: 'menu',
        disclosure: 'none',
        menuLayout: 'palette',
        placement: item.placement,
        buttonStyle: item.buttonStyle,
        items: swatches.map(swatch => ({
            type: 'textColor',
            color: swatch.color,
            label: swatch.label,
        })),
    };
}

export function mapToolbarItemsForNative(
    items: readonly EditorToolbarItem[],
    activeState: ReadonlyActiveState,
    editable: boolean,
    onRequestLink?: RichTextEditorProps['onRequestLink'],
    onRequestImage?: RichTextEditorProps['onRequestImage'],
    onRequestTextColor?: RichTextEditorProps['onRequestTextColor']
): NativeSerializedToolbarItem[] {
    return items.map((item, index) => {
        if (item.type === 'group') {
            return {
                ...item,
                icon: mapToolbarIconForNative(item.icon),
                items: item.items.map(child =>
                    mapToolbarChildForNative(
                        child,
                        activeState,
                        editable,
                        onRequestLink,
                        onRequestImage
                    )),
            };
        }

        if (item.type === 'separator') {
            return item;
        }

        if (item.type === 'textColor') {
            return mapTextColorItemForNative(item, index, activeState, editable, onRequestTextColor);
        }

        return mapToolbarChildForNative(item, activeState, editable, onRequestLink, onRequestImage);
    });
}

export function serializeRemoteSelections(
    remoteSelections?: readonly RemoteSelectionDecoration[]
): string | undefined {
    if (!remoteSelections || remoteSelections.length === 0) {
        return undefined;
    }

    const normalized = remoteSelections.map(({ cellRectangle, resolvedAt, ...selection }) => {
        const frame = resolvedAt === undefined ? undefined : normalizeNativeEditorResolvedSelectionFrame(resolvedAt);

        if (frame === null) {
            throw new Error('NativeRichTextEditor: remote resolvedAt must contain canonical decimal editorId and documentRevision');
        }

        const clientId = normalizeNativeEditorV2DecimalId(selection.clientId);

        if (clientId == null) {
            throw new Error('NativeRichTextEditor: remote clientId must be canonical decimal u64');
        }

        return {
            ...selection,
            ...(frame === undefined ? {} : { resolvedAt: frame }),
            clientId,
            anchor: requireNativeEditorV2U32(selection.anchor, 'remote selection anchor'),
            head: requireNativeEditorV2U32(selection.head, 'remote selection head'),
            ...(cellRectangle == null
                ? {}
                : {
                    cellRectangle: {
                        anchorCell: requireNativeEditorV2U32(
                            cellRectangle.anchorCell,
                            'remote selection anchor cell'
                        ),
                        headCell: requireNativeEditorV2U32(
                            cellRectangle.headCell,
                            'remote selection head cell'
                        ),
                    },
                }),
        };
    });

    return stringifyCachedJson(normalized);
}

export function serializeToolbarFrames(
    frames: readonly EditorToolbarFrame[] | null | undefined
): string | undefined {
    if (!frames || frames.length === 0) {
        return undefined;
    }

    return JSON.stringify(frames.length === 1 ? frames[0] : { frames });
}

export function parseCaretRectJson(raw: string | null | undefined): RichTextEditorCaretRect | null {
    if (!raw) {
        return null;
    }

    try {
        const parsed = JSON.parse(raw) as Record<string, unknown>;
        const x = typeof parsed.x === 'number' ? parsed.x : null;
        const y = typeof parsed.y === 'number' ? parsed.y : null;
        const width = typeof parsed.width === 'number' ? parsed.width : null;
        const height = typeof parsed.height === 'number' ? parsed.height : null;
        const editorWidth = typeof parsed.editorWidth === 'number' ? parsed.editorWidth : null;
        const editorHeight = typeof parsed.editorHeight === 'number' ? parsed.editorHeight : null;

        if (
            x == null ||
            y == null ||
            width == null ||
            height == null ||
            editorWidth == null ||
            editorHeight == null
        ) {
            return null;
        }

        return {
            x, y, width, height, editorWidth, editorHeight,
        };
    } catch {
        return null;
    }
}

export const serializedJsonCache = new WeakMap<object, string>();

export function stringifyCachedJson(value: unknown): string {
    if (value != null && typeof value === 'object') {
        const cached = serializedJsonCache.get(value);

        if (cached != null) {
            return cached;
        }

        const serialized = JSON.stringify(value);
        serializedJsonCache.set(value, serialized);

        return serialized;
    }

    return JSON.stringify(value);
}

export function useSerializedValue<T>(
    value: T | null | undefined,
    serialize: (value: T) => string | undefined,
    revision?: unknown
): string | undefined {
    const cacheRef = useRef<{
        value: T | null | undefined;
        revision: unknown;
        hasRevision: boolean;
        serialized: string | undefined;
    } | null>(null);

    const hasRevision = revision !== undefined;
    const cached = cacheRef.current;

    if (cached) {
        if (hasRevision && cached.hasRevision && Object.is(cached.revision, revision)) {
            return cached.serialized;
        }

        if (Object.is(cached.value, value) && cached.hasRevision === hasRevision) {
            return cached.serialized;
        }
    }

    const serialized = value == null ? undefined : serialize(value);

    cacheRef.current = {
        value,
        revision,
        hasRevision,
        serialized,
    };

    return serialized;
}
