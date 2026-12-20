import { type ComponentRef, useCallback, useContext, useEffect, useMemo, useRef, useState } from 'react';
import { View, useWindowDimensions } from 'react-native';
import { DEFAULT_EDITOR_TOOLBAR_ITEMS } from './EditorToolbarItems';
import { type EditorToolbarProps, type ToolbarMenuState } from './EditorToolbarTypes';
import { activeTextColor } from './TextColor';
import {
    EditorToolbarFrameOwnerContext,
    useEditorToolbarMentionState,
    allocateEditorToolbarRegistrationId,
} from './EditorToolbarRegistry';

export function useEditorToolbarState({
    activeState,
    historyState,
    onToggleBold,
    onToggleItalic,
    onToggleUnderline,
    onToggleStrike,
    onToggleBulletList,
    onSetTextAlign,
    onSetTextColor,
    onRequestTextColor,
    onToggleHeading,
    onSetParagraph,
    onToggleBlockquote,
    onToggleOrderedList,
    onIndentList,
    onOutdentList,
    onInsertHorizontalRule,
    onInsertLineBreak,
    onUndo,
    onRedo,
    onToggleMark,
    onToggleListType,
    onInsertNodeType,
    onRunCommand,
    onToolbarAction,
    onRequestLink,
    onRequestImage,
    toolbarItems = DEFAULT_EDITOR_TOOLBAR_ITEMS,
    renderToolbarIcon,
    theme,
    showTopBorder,
    preserveEditorFocus = true,
}: EditorToolbarProps) {
    const marks = useMemo(() => activeState.marks ?? {}, [ activeState.marks ]);

    const nodes = activeState.nodes ?? {};

    const commands = activeState.commands ?? {};

    const allowedMarks = activeState.allowedMarks ?? [];

    const insertableNodes = activeState.insertableNodes ?? [];

    const frameOwnerId = useContext(EditorToolbarFrameOwnerContext);

    const publishesFocusFrames = preserveEditorFocus || frameOwnerId != null;

    const rootRef = useRef<ComponentRef<typeof View> | null>(null);

    const menuCardRef = useRef<ComponentRef<typeof View> | null>(null);

    const groupButtonRefs = useRef(new Map<string, ComponentRef<typeof View> | null>());

    const { width: windowWidth, height: windowHeight } = useWindowDimensions();

    const [ expandedGroupKey, setExpandedGroupKey ] = useState<string | null>(null);

    const [ menuState, setMenuState ] = useState<ToolbarMenuState | null>(null);

    const frameOwnerIdRef = useRef(frameOwnerId);

    frameOwnerIdRef.current = frameOwnerId;

    const publishesFocusFramesRef = useRef(publishesFocusFrames);

    publishesFocusFramesRef.current = publishesFocusFrames;

    const menuStateRef = useRef(menuState);

    menuStateRef.current = menuState;

    const framePublisherMountedRef = useRef(false);

    const mentionState = useEditorToolbarMentionState();

    const toolbarInteractionActiveRef = useRef(false);

    const framePublishAnimationFramesRef = useRef<number[]>([]);

    const framePublishTimeoutsRef = useRef<ReturnType<typeof setTimeout>[]>([]);

    const registrationIdRef = useRef<number | null>(null);

    const menuRegistrationIdRef = useRef<number | null>(null);

    if (registrationIdRef.current == null) {
        registrationIdRef.current = allocateEditorToolbarRegistrationId();
    }

    if (menuRegistrationIdRef.current == null) {
        menuRegistrationIdRef.current = allocateEditorToolbarRegistrationId();
    }

    useEffect(() => {
        framePublisherMountedRef.current = true;

        return () => {
            framePublisherMountedRef.current = false;
        };
    }, []);

    const isMarkActive = useCallback((mark: string) => !!marks[mark], [ marks ]);

    const canIndentList = !!commands['indentList'];

    const canOutdentList = !!commands['outdentList'];

    const shouldRenderMentionSuggestions =
        publishesFocusFrames && mentionState != null && mentionState.suggestions.length > 0;

    return {
        onToggleMark,
        onToggleBold,
        onToggleItalic,
        onToggleUnderline,
        onToggleStrike,
        onToggleListType,
        onToggleBulletList,
        onToggleOrderedList,
        onRequestLink,
        onRequestImage,
        onSetTextAlign,
        onSetTextColor,
        onRequestTextColor,
        onToggleHeading,
        onSetParagraph,
        onToggleBlockquote,
        onInsertNodeType,
        onInsertLineBreak,
        onInsertHorizontalRule,
        onRunCommand,
        onIndentList,
        onOutdentList,
        onUndo,
        onRedo,
        onToolbarAction,
        isMarkActive,
        markAttrs: activeState.markAttrs,
        allowedMarks,
        insertableNodes,
        textAlign: activeState.textAlign ?? null,
        textColor: activeTextColor({ markAttrs: activeState.markAttrs ?? {} }),
        nodes,
        commands,
        canIndentList,
        canOutdentList,
        historyState,
        toolbarItems,
        renderToolbarIcon,
        expandedGroupKey,
        menuState,
        showTopBorder,
        theme,
        registrationIdRef,
        rootRef,
        publishesFocusFrames,
        frameOwnerId,
        framePublisherMountedRef,
        publishesFocusFramesRef,
        frameOwnerIdRef,
        menuRegistrationIdRef,
        menuCardRef,
        menuStateRef,
        framePublishAnimationFramesRef,
        framePublishTimeoutsRef,
        windowHeight,
        windowWidth,
        toolbarInteractionActiveRef,
        setExpandedGroupKey,
        setMenuState,
        shouldRenderMentionSuggestions,
        preserveEditorFocus,
        groupButtonRefs,
        mentionState,
    };
}
