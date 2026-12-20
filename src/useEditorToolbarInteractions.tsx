import { useCallback, useEffect, useState } from 'react';
import { Keyboard, type KeyboardEvent } from 'react-native';
import { type useEditorToolbarState } from './useEditorToolbarState';
import { type useEditorToolbarItems } from './useEditorToolbarItems';
import {
    unregisterEditorToolbarFrame,
    registerEditorToolbarFrame,
    endEditorToolbarInteraction,
    beginEditorToolbarInteraction,
} from './EditorToolbarRegistry';
import { KEYBOARD_FRAME_REMEASURE_DELAYS_MS } from './EditorToolbarVisuals';
import { type ToolbarButton, type ToolbarGroupButton } from './EditorToolbarTypes';

export function useEditorToolbarInteractions(
    context: Pick<
        ReturnType<typeof useEditorToolbarState>,
        | 'showTopBorder'
        | 'theme'
        | 'registrationIdRef'
        | 'rootRef'
        | 'publishesFocusFrames'
        | 'frameOwnerId'
        | 'framePublisherMountedRef'
        | 'publishesFocusFramesRef'
        | 'frameOwnerIdRef'
        | 'menuRegistrationIdRef'
        | 'menuCardRef'
        | 'menuState'
        | 'menuStateRef'
        | 'framePublishAnimationFramesRef'
        | 'framePublishTimeoutsRef'
        | 'expandedGroupKey'
        | 'windowHeight'
        | 'windowWidth'
        | 'toolbarInteractionActiveRef'
        | 'setExpandedGroupKey'
        | 'setMenuState'
        | 'shouldRenderMentionSuggestions'
        | 'preserveEditorFocus'
        | 'groupButtonRefs'
    > &
        Pick<
            ReturnType<typeof useEditorToolbarItems>,
            'startItems' | 'scrollItems' | 'endItems' | 'groupsByKey'
        >
) {
    const {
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
        menuState,
        menuStateRef,
        framePublishAnimationFramesRef,
        framePublishTimeoutsRef,
        expandedGroupKey,
        startItems,
        scrollItems,
        endItems,
        windowHeight,
        windowWidth,
        toolbarInteractionActiveRef,
        groupsByKey,
        setExpandedGroupKey,
        setMenuState,
        shouldRenderMentionSuggestions,
        preserveEditorFocus,
        groupButtonRefs,
    } = context;

    const resolvedShowTopBorder = showTopBorder ?? theme?.showTopBorder ?? true;
    const [ menuKeyboardTop, setMenuKeyboardTop ] = useState<number>();

    const publishToolbarFrame = useCallback(() => {
        const registrationId = registrationIdRef.current;
        const toolbar = rootRef.current;

        if (!publishesFocusFrames || registrationId == null || !toolbar) {
            if (registrationId != null) {
                unregisterEditorToolbarFrame(registrationId);
            }

            return;
        }

        if (typeof toolbar.measureInWindow !== 'function') {
            return;
        }

        const measuredFrameOwnerId = frameOwnerId;

        toolbar.measureInWindow((x, y, width, height) => {
            if (
                !framePublisherMountedRef.current ||
                !publishesFocusFramesRef.current ||
                frameOwnerIdRef.current !== measuredFrameOwnerId
            ) {
                return;
            }

            registerEditorToolbarFrame(
                registrationId,
                { x, y, width, height },
                measuredFrameOwnerId
            );
        });
    }, [ frameOwnerId,
        frameOwnerIdRef,
        framePublisherMountedRef,
        publishesFocusFrames,
        publishesFocusFramesRef,
        registrationIdRef,
        rootRef ]);

    const publishMenuFrame = useCallback(() => {
        const registrationId = menuRegistrationIdRef.current;
        const menuCard = menuCardRef.current;

        if (!publishesFocusFrames || menuState == null || registrationId == null || !menuCard) {
            if (registrationId != null) {
                unregisterEditorToolbarFrame(registrationId);
            }

            return;
        }

        if (typeof menuCard.measureInWindow !== 'function') {
            return;
        }

        const measuredFrameOwnerId = frameOwnerId;
        const measuredMenuState = menuState;

        menuCard.measureInWindow((x, y, width, height) => {
            if (
                !framePublisherMountedRef.current ||
                !publishesFocusFramesRef.current ||
                frameOwnerIdRef.current !== measuredFrameOwnerId ||
                menuStateRef.current !== measuredMenuState
            ) {
                return;
            }

            registerEditorToolbarFrame(
                registrationId,
                { x, y, width, height },
                measuredFrameOwnerId
            );
        });
    }, [ frameOwnerId,
        frameOwnerIdRef,
        framePublisherMountedRef,
        menuCardRef,
        menuRegistrationIdRef,
        menuState,
        menuStateRef,
        publishesFocusFrames,
        publishesFocusFramesRef ]);

    const publishToolbarFrames = useCallback(() => {
        publishToolbarFrame();
        publishMenuFrame();
    }, [ publishMenuFrame, publishToolbarFrame ]);

    const cancelScheduledFramePublishes = useCallback(() => {
        framePublishAnimationFramesRef.current.forEach(frame => cancelAnimationFrame(frame));
        framePublishAnimationFramesRef.current = [];
        framePublishTimeoutsRef.current.forEach(timeout => clearTimeout(timeout));
        framePublishTimeoutsRef.current = [];
    }, [ framePublishAnimationFramesRef, framePublishTimeoutsRef ]);

    const scheduleToolbarFramePublish = useCallback(() => {
        if (!publishesFocusFrames) {
            return;
        }

        cancelScheduledFramePublishes();
        publishToolbarFrames();

        framePublishAnimationFramesRef.current.push(requestAnimationFrame(publishToolbarFrames));

        KEYBOARD_FRAME_REMEASURE_DELAYS_MS.forEach(delay => {
            framePublishTimeoutsRef.current.push(setTimeout(publishToolbarFrames, delay));
        });
    }, [ publishesFocusFrames,
        cancelScheduledFramePublishes,
        publishToolbarFrames,
        framePublishAnimationFramesRef,
        framePublishTimeoutsRef ]);

    const handleToolbarLayout = useCallback(() => {
        requestAnimationFrame(publishToolbarFrame);
    }, [ publishToolbarFrame ]);

    const handleMenuLayout = useCallback(() => {
        requestAnimationFrame(publishMenuFrame);
    }, [ publishMenuFrame ]);

    useEffect(() => {
        if (!publishesFocusFrames) {
            const registrationId = registrationIdRef.current;

            if (registrationId != null) {
                unregisterEditorToolbarFrame(registrationId);
            }

            return;
        }

        const frame = requestAnimationFrame(publishToolbarFrame);

        return () => cancelAnimationFrame(frame);
    }, [ expandedGroupKey,
        menuState?.groupKey,
        publishesFocusFrames,
        publishToolbarFrame,
        startItems.length,
        scrollItems.length,
        endItems.length,
        windowHeight,
        windowWidth,
        registrationIdRef ]);

    useEffect(() => {
        if (!publishesFocusFrames || menuState == null) {
            const registrationId = menuRegistrationIdRef.current;

            if (registrationId != null) {
                unregisterEditorToolbarFrame(registrationId);
            }

            return;
        }

        const frame = requestAnimationFrame(publishMenuFrame);

        return () => cancelAnimationFrame(frame);
    }, [ menuState,
        publishesFocusFrames,
        publishMenuFrame,
        windowHeight,
        windowWidth,
        menuRegistrationIdRef ]);

    useEffect(() => {
        const registrationId = registrationIdRef.current;
        const menuRegistrationId = menuRegistrationIdRef.current;

        return () => {
            cancelScheduledFramePublishes();

            if (toolbarInteractionActiveRef.current) {
                toolbarInteractionActiveRef.current = false;
                endEditorToolbarInteraction();
            }

            if (registrationId != null) {
                unregisterEditorToolbarFrame(registrationId);
            }

            if (menuRegistrationId != null) {
                unregisterEditorToolbarFrame(menuRegistrationId);
            }
        };
    }, [ cancelScheduledFramePublishes, menuRegistrationIdRef, registrationIdRef, toolbarInteractionActiveRef ]);

    useEffect(() => {
        if (!publishesFocusFrames && menuState == null) {
            cancelScheduledFramePublishes();

            return;
        }

        const updateKeyboard = (event?: KeyboardEvent) => {
            if (menuState != null) {
                setMenuKeyboardTop(event?.endCoordinates.screenY);
            }
            scheduleToolbarFramePublish();
        };

        const subscriptions = [
            Keyboard.addListener('keyboardDidShow', updateKeyboard),
            Keyboard.addListener('keyboardDidHide', () => updateKeyboard()),
            Keyboard.addListener('keyboardDidChangeFrame', updateKeyboard),
        ];

        return () => {
            subscriptions.forEach(subscription => subscription.remove());
            cancelScheduledFramePublishes();
        };
    }, [ cancelScheduledFramePublishes, menuState, publishesFocusFrames, scheduleToolbarFramePublish ]);

    useEffect(() => {
        if (expandedGroupKey != null && !groupsByKey.has(expandedGroupKey)) {
            setExpandedGroupKey(null);
        }
    }, [ expandedGroupKey, groupsByKey, setExpandedGroupKey ]);

    useEffect(() => {
        if (menuState != null && !groupsByKey.has(menuState.groupKey)) {
            setMenuState(null);
        }
    }, [ groupsByKey, menuState, setMenuState ]);

    useEffect(() => {
        if (shouldRenderMentionSuggestions) {
            setExpandedGroupKey(null);
            setMenuState(null);
        }
    }, [ setExpandedGroupKey, setMenuState, shouldRenderMentionSuggestions ]);

    const handleButtonPress = useCallback((button: ToolbarButton) => {
        button.action();

        if (button.groupKey) {
            setExpandedGroupKey(current => (current === button.groupKey ? null : current));
        }

        setMenuState(null);
    }, [ setExpandedGroupKey, setMenuState ]);

    const handleToolbarPressIn = useCallback(() => {
        if (preserveEditorFocus && !toolbarInteractionActiveRef.current) {
            toolbarInteractionActiveRef.current = true;
            beginEditorToolbarInteraction();
        }
    }, [ preserveEditorFocus, toolbarInteractionActiveRef ]);

    const handleToolbarPressOut = useCallback(() => {
        if (preserveEditorFocus && toolbarInteractionActiveRef.current) {
            toolbarInteractionActiveRef.current = false;
            endEditorToolbarInteraction();
        }
    }, [ preserveEditorFocus, toolbarInteractionActiveRef ]);

    const handleGroupPress = useCallback((group: ToolbarGroupButton) => {
        if (group.isDisabled) {
            return;
        }

        if (group.presentation === 'expand') {
            setMenuState(null);
            setExpandedGroupKey(current => (current === group.key ? null : group.key));

            return;
        }

        const anchor = groupButtonRefs.current.get(group.key);

        if (!anchor) {
            return;
        }

        anchor.measureInWindow((x, y, width, height) => {
            setExpandedGroupKey(null);
            setMenuKeyboardTop(Keyboard.metrics()?.screenY);

            setMenuState(current =>
                current?.groupKey === group.key
                    ? null
                    : {
                        groupKey: group.key,
                        x,
                        y,
                        width,
                        height,
                    });
        });
    }, [ groupButtonRefs, setExpandedGroupKey, setMenuState ]);

    return {
        menuKeyboardTop,
        handleToolbarPressIn,
        handleToolbarPressOut,
        handleGroupPress,
        handleButtonPress,
        handleToolbarLayout,
        resolvedShowTopBorder,
        handleMenuLayout,
    };
}
