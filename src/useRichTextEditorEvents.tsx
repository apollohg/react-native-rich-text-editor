import { useCallback, useLayoutEffect, useRef } from 'react';
import { PixelRatio, Platform, type NativeSyntheticEvent } from 'react-native';
import { normalizeNativeEditorV2DecimalId, type Selection } from './NativeEditorBridge';
import { setActiveEditorToolbarFrameOwnerForEditor } from './EditorToolbar';
import { type useRichTextEditorState } from './useRichTextEditorState';
import { type useRichTextEditorUpdates } from './useRichTextEditorUpdates';
import { type useRichTextEditorCommands } from './useRichTextEditorCommands';
import {
    type NativeUpdateEvent,
    type NativeEditorErrorBinding,
    type NativeErrorEvent,
    type NativeExternalTextCompositionEvent,
    type NativeSelectionEvent,
    type NativeFocusEvent,
    type NativeContentHeightEvent,
    type NativeAtomLayoutEvent,
    type NativeAtomPosition,
    type NativeToolbarActionEvent,
    type NativeTableSelectionGeometryEvent,
    type NativeInlineNodePressEvent,
} from './RichTextEditorNativeTypes';
import { describeRejectedV2Record, localOperationError } from './NativeEditorResultNormalization';
import {
    INVALID_INLINE_NODE_ATTRIBUTES_ERROR_CODE,
    INVALID_INLINE_NODE_ATTRIBUTES_MESSAGE,
} from './inlineNodes';
import { parseJsonObject } from './JsonObject';
import {
    isSameTableSelectionGeometry,
    normalizeNativeTableSelectionGeometry,
} from './TableNormalization';
import { type TableSelectionGeometry } from './TableTypes';
import {
    acceptNativeCommitPayload,
    isRecord,
    externalCompositionErrorPayload,
    parseSelectionFromUpdate,
    publicSelection,
    LINK_TOOLBAR_ACTION_KEY,
    IMAGE_TOOLBAR_ACTION_KEY,
    TEXT_COLOR_TOOLBAR_ACTION_KEY,
} from './RichTextEditorSerialization';

export function useRichTextEditorEvents(
    context: Pick<
        ReturnType<typeof useRichTextEditorState>,
        | 'editorId'
        | 'documentHandle'
        | 'lastAcceptedNativeCommitRevisionRef'
        | 'lastNativeDrivenRevisionRef'
        | 'document'
        | 'onLocalCommitRef'
        | 'nativeErrorBindingRef'
        | 'nativeErrorBinding'
        | 'externalCompositionManager'
        | 'scalarSelectionRef'
        | 'selectionRef'
        | 'onSelectionChangeRef'
        | 'onTableSelectionGeometryChangeRef'
        | 'setTableSelection'
        | 'isFocusedRef'
        | 'toolbarFrameOwnerId'
        | 'setIsFocused'
        | 'onFocusRef'
        | 'onBlurRef'
        | 'heightBehavior'
        | 'setAutoGrowHeight'
        | 'setAtomContentWidth'
        | 'setNativeAtomViewport'
        | 'setAtomPositions'
        | 'onToolbarActionRef'
        | 'onPressInlineNodeRef'
    > &
        Pick<
            ReturnType<typeof useRichTextEditorUpdates>,
            | 'refreshAtomsFromUpdate'
            | 'applyTypedUpdateState'
            | 'applyUpdateState'
            | 'applySelectionEventState'
            | 'updateAtomSelection'
        > &
        Pick<
            ReturnType<typeof useRichTextEditorCommands>,
            'openLinkRequest' | 'openImageRequest' | 'openTextColorRequest'
        >
) {
    const {
        editorId,
        documentHandle,
        lastAcceptedNativeCommitRevisionRef,
        lastNativeDrivenRevisionRef,
        refreshAtomsFromUpdate,
        applyTypedUpdateState,
        document,
        onLocalCommitRef,
        nativeErrorBindingRef,
        nativeErrorBinding,
        externalCompositionManager,
        scalarSelectionRef,
        applyUpdateState,
        applySelectionEventState,
        selectionRef,
        updateAtomSelection,
        onSelectionChangeRef,
        onTableSelectionGeometryChangeRef,
        setTableSelection,
        isFocusedRef,
        toolbarFrameOwnerId,
        setIsFocused,
        onFocusRef,
        onBlurRef,
        heightBehavior,
        setAutoGrowHeight,
        setAtomContentWidth,
        setNativeAtomViewport,
        setAtomPositions,
        openLinkRequest,
        openImageRequest,
        openTextColorRequest,
        onToolbarActionRef,
        onPressInlineNodeRef,
    } = context;

    const admitNativeBindingEvent = useCallback(
        (payload: unknown): NativeEditorErrorBinding | null => {
            if (!isRecord(payload)) {
                return null;
            }

            const currentBinding = nativeErrorBindingRef.current;

            if (
                currentBinding !== nativeErrorBinding ||
                !currentBinding.mounted ||
                currentBinding.generation !== nativeErrorBinding.generation ||
                currentBinding.handle !== nativeErrorBinding.handle ||
                currentBinding.editorId !== nativeErrorBinding.editorId ||
                nativeErrorBinding.handle.isDestroyed
            ) {
                return null;
            }

            const presentedEditorId = payload.editorId;

            if (
                typeof presentedEditorId !== 'string' ||
                normalizeNativeEditorV2DecimalId(presentedEditorId) !== presentedEditorId ||
                presentedEditorId !== nativeErrorBinding.editorId
            ) {
                return null;
            }

            return currentBinding;
        },
        [ nativeErrorBinding, nativeErrorBindingRef ]
    );

    const isForThisEditor = useCallback(
        (payload: { editorId: string }) => payload.editorId === editorId,
        [ editorId ]
    );

    const handleEditorUpdate = useCallback(
        (event: NativeSyntheticEvent<NativeUpdateEvent>) => {
            if (admitNativeBindingEvent(event.nativeEvent) == null) {
                return;
            }

            const accepted = acceptNativeCommitPayload(
                event.nativeEvent,
                documentHandle.editorId,
                lastAcceptedNativeCommitRevisionRef.current
            );

            if (accepted == null) {
                return;
            }

            const onLocalCommit = onLocalCommitRef.current;
            // Record both native-scoped revisions before any observable
            // state/callback/refresh work. This makes duplicate delivery and
            // the handle's same-revision signal deterministic.
            lastAcceptedNativeCommitRevisionRef.current = accepted.documentRevision;
            lastNativeDrivenRevisionRef.current = accepted.documentRevision;
            refreshAtomsFromUpdate(accepted.snapshot);
            applyTypedUpdateState(accepted.snapshot);
            // The adapter already committed; re-read for content callbacks.
            document.refresh();
            onLocalCommit?.();
        },
        [ admitNativeBindingEvent,
            applyTypedUpdateState,
            document,
            documentHandle.editorId,
            lastAcceptedNativeCommitRevisionRef,
            lastNativeDrivenRevisionRef,
            onLocalCommitRef,
            refreshAtomsFromUpdate ]
    );

    const handleEditorError = useCallback(
        (event: NativeSyntheticEvent<NativeErrorEvent>) => {
            const payload = event?.nativeEvent;
            const binding = admitNativeBindingEvent(payload);

            if (binding == null || !isRecord(payload)) {
                return;
            }

            binding.handle.bridge._emitAutonomousError(payload.error);
        },
        [ admitNativeBindingEvent ]
    );

    const handleExternalTextCompositionEnd = useCallback(
        (event: NativeSyntheticEvent<NativeExternalTextCompositionEvent>) => {
            const payload = event?.nativeEvent;
            const binding = admitNativeBindingEvent(payload);

            if (binding == null || !isRecord(payload)) {
                return;
            }

            if (typeof payload.resultJson !== 'string') {
                return;
            }

            try {
                externalCompositionManager.handleNativeEnd(binding.editorId, payload.resultJson);
            } catch (error) {
                binding.handle.bridge._emitAutonomousError(externalCompositionErrorPayload(error));
            }
        },
        [ admitNativeBindingEvent, externalCompositionManager ]
    );

    const handleSelectionChange = useCallback(
        (event: NativeSyntheticEvent<NativeSelectionEvent>) => {
            if (admitNativeBindingEvent(event.nativeEvent) == null) {
                return;
            }

            const { anchor, head, stateJson } = event.nativeEvent;
            let selection: Selection = { type: 'text', anchor, head };
            const parsed = applySelectionEventState(stateJson);

            if (typeof stateJson === 'string' && stateJson.length > 0 && parsed == null) {
                return;
            }

            const parsedSelection = parseSelectionFromUpdate(parsed?.selection);

            if (parsedSelection) {
                selection = parsedSelection;
            }

            scalarSelectionRef.current = selection.type === 'text' &&
                selection.anchorScalar != null && selection.headScalar != null
                ? { anchor: selection.anchorScalar, head: selection.headScalar }
                : { anchor, head };

            selectionRef.current = selection;
            updateAtomSelection(selection);
            onSelectionChangeRef.current?.(publicSelection(selection));
        },
        [ admitNativeBindingEvent,
            applySelectionEventState,
            onSelectionChangeRef,
            scalarSelectionRef,
            selectionRef,
            updateAtomSelection ]
    );

    const deliveredTableSelectionGeometryRef = useRef<TableSelectionGeometry | null>(null);

    // Clear overlays before an owner's passive cleanup destroys the document.
    useLayoutEffect(
        () => () => {
            if (deliveredTableSelectionGeometryRef.current == null) {
                return;
            }

            deliveredTableSelectionGeometryRef.current = null;
            onTableSelectionGeometryChangeRef.current?.(null);
        },
        [ onTableSelectionGeometryChangeRef ]
    );

    const handleTableSelectionGeometry = useCallback(
        (event: NativeSyntheticEvent<NativeTableSelectionGeometryEvent>) => {
            const payload = normalizeNativeTableSelectionGeometry(event?.nativeEvent);

            if (payload == null) {
                if (__DEV__) {
                    console.error(
                        'NativeEditorBridge: native table selection geometry was rejected',
                        describeRejectedV2Record(event?.nativeEvent)
                    );
                }

                return;
            }

            if (payload.kind === 'cleared') {
                setTableSelection(current =>
                    current?.geometry.editorId === payload.editorId ? null : current);

                if (deliveredTableSelectionGeometryRef.current?.editorId !== payload.editorId) {
                    return;
                }

                deliveredTableSelectionGeometryRef.current = null;
                onTableSelectionGeometryChangeRef.current?.(null);

                return;
            }

            if (documentHandle.isDestroyed || !isForThisEditor(payload.geometry)) {
                return;
            }

            const received: TableSelectionGeometry = {
                ...payload.geometry,
                ownerId: toolbarFrameOwnerId,
            };

            const delivered = deliveredTableSelectionGeometryRef.current;
            const unchanged = delivered != null && isSameTableSelectionGeometry(delivered, received);
            const geometry = unchanged ? delivered : received;
            deliveredTableSelectionGeometryRef.current = geometry;

            setTableSelection({
                geometry,
                obstructions: payload.obstructions,
                editMenuVisible: payload.editMenuVisible,
            });

            if (!unchanged) {
                onTableSelectionGeometryChangeRef.current?.(geometry);
            }
        },
        [ documentHandle.isDestroyed,
            isForThisEditor,
            onTableSelectionGeometryChangeRef,
            setTableSelection,
            toolbarFrameOwnerId ]
    );

    const handleFocusChange = useCallback(
        (event: NativeSyntheticEvent<NativeFocusEvent>) => {
            if (documentHandle.isDestroyed || !isForThisEditor(event.nativeEvent)) {
                return;
            }

            const focused = event.nativeEvent.isFocused;
            const wasFocused = isFocusedRef.current;
            isFocusedRef.current = focused;
            setActiveEditorToolbarFrameOwnerForEditor(toolbarFrameOwnerId, focused);
            setIsFocused(focused);

            if (focused && !wasFocused) {
                onFocusRef.current?.();
            } else if (!focused && wasFocused) {
                onBlurRef.current?.();
            }
        },
        [ documentHandle.isDestroyed,
            isFocusedRef,
            isForThisEditor,
            onBlurRef,
            onFocusRef,
            setIsFocused,
            toolbarFrameOwnerId ]
    );

    const handleContentHeightChange = useCallback(
        (event: NativeSyntheticEvent<NativeContentHeightEvent>) => {
            if (documentHandle.isDestroyed || !isForThisEditor(event.nativeEvent)) {
                return;
            }

            if (heightBehavior !== 'autoGrow') {
                return;
            }

            const density = Platform.OS === 'android' ? PixelRatio.get() : 1;
            const nextHeight = Math.ceil(event.nativeEvent.contentHeight / density);

            if (!(nextHeight > 0)) {
                return;
            }

            setAutoGrowHeight(prev => (prev === nextHeight ? prev : nextHeight));
        },
        [ documentHandle.isDestroyed, heightBehavior, isForThisEditor, setAutoGrowHeight ]
    );

    const handleAtomLayout = useCallback(
        (event: NativeSyntheticEvent<NativeAtomLayoutEvent>) => {
            if (documentHandle.isDestroyed || !isForThisEditor(event.nativeEvent)) {
                return;
            }

            const width = event.nativeEvent.width;

            if (!Number.isFinite(width) || width < 0) {
                return;
            }

            setAtomContentWidth(current => (current === width ? current : width));
            const viewport = event.nativeEvent.viewport;

            if (
                viewport &&
                Number.isFinite(viewport.y) &&
                Number.isFinite(viewport.height) &&
                viewport.height >= 0
            ) {
                setNativeAtomViewport(previous =>
                    previous?.y === viewport.y && previous.height === viewport.height
                        ? previous
                        : viewport);
            }

            const positions = event.nativeEvent.positions;

            if (!Array.isArray(positions)) {
                return;
            }

            const next = new Map<string, NativeAtomPosition>();

            for (const position of positions as NativeAtomPosition[]) {
                if (
                    typeof position?.key !== 'string' ||
                    !Number.isFinite(position.x) ||
                    !Number.isFinite(position.y) ||
                    (position.hostX !== undefined && !Number.isFinite(position.hostX)) ||
                    (position.hostY !== undefined && !Number.isFinite(position.hostY)) ||
                    (position.width !== undefined &&
                        (!Number.isFinite(position.width) || position.width < 0))
                ) {
                    continue;
                }

                next.set(position.key, position);
            }

            setAtomPositions(current => {
                if (current.size !== next.size) {
                    return next;
                }

                for (const [ key, position ] of next) {
                    const previous = current.get(key);

                    if (
                        previous?.x !== position.x ||
                        previous.hostX !== position.hostX ||
                        previous.hostY !== position.hostY ||
                        previous.y !== position.y ||
                        previous.height !== position.height ||
                        previous.width !== position.width
                    ) {
                        return next;
                    }
                }

                return current;
            });
        },
        [ documentHandle.isDestroyed,
            isForThisEditor,
            setAtomContentWidth,
            setAtomPositions,
            setNativeAtomViewport ]
    );

    const handleToolbarAction = useCallback(
        (event: NativeSyntheticEvent<NativeToolbarActionEvent>) => {
            if (documentHandle.isDestroyed || !isForThisEditor(event.nativeEvent)) {
                return;
            }

            const { key, updateJson, stateJson, documentRevision } = event.nativeEvent;

            // A toolbar event carrying update data is a native commit. It
            // must satisfy the same atomic admission path as typing; a pure
            // action (link/image/custom key) has no commit to refresh.
            if (updateJson != null || documentRevision != null) {
                if (typeof updateJson === 'string' && typeof documentRevision === 'string') {
                    const accepted = acceptNativeCommitPayload(
                        {
                            editorId: event.nativeEvent.editorId,
                            documentRevision,
                            updateJson,
                        },
                        documentHandle.editorId,
                        lastAcceptedNativeCommitRevisionRef.current
                    );

                    if (accepted != null) {
                        lastAcceptedNativeCommitRevisionRef.current = accepted.documentRevision;
                        lastNativeDrivenRevisionRef.current = accepted.documentRevision;
                        refreshAtomsFromUpdate(accepted.snapshot);
                        applyTypedUpdateState(accepted.snapshot);
                        document.refresh();
                        onLocalCommitRef.current?.();
                    }
                }
            } else if (typeof stateJson === 'string') {
                applyUpdateState(stateJson);
            }

            if (key === LINK_TOOLBAR_ACTION_KEY) {
                openLinkRequest();

                return;
            }

            if (key === IMAGE_TOOLBAR_ACTION_KEY) {
                openImageRequest();

                return;
            }

            if (key === TEXT_COLOR_TOOLBAR_ACTION_KEY) {
                openTextColorRequest();

                return;
            }

            onToolbarActionRef.current?.(key);
        },
        [ applyTypedUpdateState,
            applyUpdateState,
            document,
            documentHandle.editorId,
            documentHandle.isDestroyed,
            isForThisEditor,
            lastAcceptedNativeCommitRevisionRef,
            lastNativeDrivenRevisionRef,
            onLocalCommitRef,
            onToolbarActionRef,
            openImageRequest,
            openLinkRequest,
            openTextColorRequest,
            refreshAtomsFromUpdate ]
    );

    const handleInlineNodePress = useCallback(
        (event: NativeSyntheticEvent<NativeInlineNodePressEvent>) => {
            if (documentHandle.isDestroyed || !isForThisEditor(event.nativeEvent)) {
                return;
            }

            const {
                nodeType,
                docPos,
                attrsJson,
                text,
                documentRevision,
            } = event.nativeEvent;

            const attrs = parseJsonObject(attrsJson);

            if (attrs == null) {
                documentHandle.bridge._emitAutonomousError(
                    externalCompositionErrorPayload(
                        localOperationError(
                            INVALID_INLINE_NODE_ATTRIBUTES_ERROR_CODE,
                            INVALID_INLINE_NODE_ATTRIBUTES_MESSAGE
                        )
                    )
                );

                return;
            }

            onPressInlineNodeRef.current?.({
                nodeType,
                docPos,
                attrs,
                text,
                documentVersion: documentRevision,
            });
        },
        [ documentHandle, isForThisEditor, onPressInlineNodeRef ]
    );

    return {
        isForThisEditor,
        handleEditorUpdate,
        handleEditorError,
        handleExternalTextCompositionEnd,
        handleSelectionChange,
        handleTableSelectionGeometry,
        handleFocusChange,
        handleContentHeightChange,
        handleAtomLayout,
        handleToolbarAction,
        handleInlineNodePress,
    };
}
