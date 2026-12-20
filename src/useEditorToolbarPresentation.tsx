import { Modal, Pressable, ScrollView, Text, TouchableOpacity, View } from 'react-native';
import { type useEditorToolbarState } from './useEditorToolbarState';
import { type useEditorToolbarItems } from './useEditorToolbarItems';
import { type useEditorToolbarInteractions } from './useEditorToolbarInteractions';
import {
    GROUP_CONTENT_PADDING,
    resolveMenuFrame,
    resolveToolbarButtonVisuals,
    resolveToolbarMetrics,
    styles,
    ToolbarIcon,
    TOOLBAR_RADIUS,
    resolveMentionSuggestionDisplayLabel,
    TOOLBAR_BG,
    MENU_BORDER,
} from './EditorToolbarVisuals';
import { type EditorToolbarGroupDisclosure, type ToolbarButton, type ToolbarRenderedItem } from './EditorToolbarTypes';

export function useEditorToolbarPresentation(
    context: Pick<
        ReturnType<typeof useEditorToolbarState>,
        | 'menuState'
        | 'renderToolbarIcon'
        | 'theme'
        | 'windowHeight'
        | 'windowWidth'
        | 'groupButtonRefs'
        | 'rootRef'
        | 'shouldRenderMentionSuggestions'
        | 'mentionState'
        | 'setMenuState'
        | 'menuCardRef'
    > &
        Pick<
            ReturnType<typeof useEditorToolbarItems>,
            'groupsByKey' | 'startItems' | 'scrollItems' | 'endItems'
        > &
        Pick<
            ReturnType<typeof useEditorToolbarInteractions>,
            | 'handleToolbarPressIn'
            | 'handleToolbarPressOut'
            | 'handleGroupPress'
            | 'handleButtonPress'
            | 'handleToolbarLayout'
            | 'resolvedShowTopBorder'
            | 'handleMenuLayout'
            | 'menuKeyboardTop'
        >
) {
    const {
        menuState,
        groupsByKey,
        renderToolbarIcon,
        theme,
        windowHeight,
        windowWidth,
        groupButtonRefs,
        handleToolbarPressIn,
        handleToolbarPressOut,
        handleGroupPress,
        handleButtonPress,
        rootRef,
        handleToolbarLayout,
        resolvedShowTopBorder,
        startItems,
        shouldRenderMentionSuggestions,
        mentionState,
        setMenuState,
        scrollItems,
        endItems,
        menuCardRef,
        handleMenuLayout,
        menuKeyboardTop,
    } = context;

    const menuGroup = menuState != null ? (groupsByKey.get(menuState.groupKey) ?? null) : null;

    const {
        toolbarHeight: resolvedToolbarHeight,
        buttonHeight: resolvedButtonHeight,
        paddingVertical: resolvedToolbarPaddingV,
    } = resolveToolbarMetrics(theme);

    const resolvedSeparatorHeight = Math.max(16, resolvedButtonHeight - 12);

    const resolveButtonVisuals = (
        button: Pick<ToolbarButton, 'buttonStyle' | 'isActive' | 'isDisabled'>
    ) => resolveToolbarButtonVisuals(button, theme, resolvedButtonHeight);

    const swatchForegroundColor = resolveButtonVisuals({
        buttonStyle: undefined,
        isActive: false,
        isDisabled: false,
    }).color;

    const renderButton = (
        button: Pick<
            ToolbarButton,
            'key' | 'label' | 'icon' | 'buttonStyle' | 'isActive' | 'isDisabled'
        >,
        onPress: () => void,
        options?: {
            anchorGroupKey?: string;
            disclosure?: EditorToolbarGroupDisclosure;
            expanded?: boolean;
        }
    ) => {
        const visuals = resolveButtonVisuals(button);
        const anchorGroupKey = options?.anchorGroupKey;
        const sizesToContent = anchorGroupKey != null && button.buttonStyle?.width == null;

        return (
            <View
                key={button.key}
                ref={
                    anchorGroupKey == null
                        ? undefined
                        : node => {
                            if (node) {
                                groupButtonRefs.current.set(anchorGroupKey, node);
                            } else {
                                groupButtonRefs.current.delete(anchorGroupKey);
                            }
                        }
                }
                collapsable={false}
                style={styles.buttonAnchor}
            >
                <TouchableOpacity
                    onPressIn={handleToolbarPressIn}
                    onPressOut={handleToolbarPressOut}
                    onPress={onPress}
                    disabled={button.isDisabled}
                    style={[
                        styles.button,
                        {
                            width: sizesToContent ? undefined : visuals.width,
                            minWidth: sizesToContent
                                ? Math.max(visuals.width, visuals.minWidth ?? 0)
                                : visuals.minWidth,
                            paddingHorizontal: sizesToContent ? GROUP_CONTENT_PADDING / 2 : undefined,
                            height: resolvedButtonHeight,
                            borderRadius: visuals.borderRadius,
                            backgroundColor: visuals.backgroundColor,
                        },
                    ]}
                    activeOpacity={0.5}
                    accessibilityRole={'button'}
                    accessibilityLabel={button.label}
                    accessibilityState={{
                        selected: button.isActive,
                        disabled: button.isDisabled,
                        expanded: options?.expanded,
                    }}
                >
                    <View>
                        <ToolbarIcon
                            icon={button.icon}
                            itemKey={button.key}
                            isActive={button.isActive === true}
                            isDisabled={button.isDisabled === true}
                            renderToolbarIcon={renderToolbarIcon}
                            color={visuals.color}
                            size={visuals.iconSize}
                        />
                    </View>
                    {options?.disclosure && options.disclosure !== 'none' ? (
                        <View testID="toolbar-disclosure" accessible={false} style={styles.groupDisclosure}>
                            <View style={[ styles.groupChevron, options.disclosure === 'up' && styles.groupChevronUp, { borderColor: visuals.color } ]} />
                        </View>
                    ) : null}
                </TouchableOpacity>
            </View>
        );
    };

    const renderSeparator = (key: string) => (
        <View
            key={key}
            style={[
                styles.separator,
                { height: resolvedSeparatorHeight },
                theme?.separatorColor != null ? { backgroundColor: theme.separatorColor } : null,
            ]}
        />
    );

    const renderToolbarItems = (items: ToolbarRenderedItem[]) =>
        items.map(item => {
            if (item.type === 'separator') {
                return renderSeparator(item.key);
            }

            if (item.type === 'group') {
                return renderButton(
                    {
                        key: item.group.key,
                        label: item.group.label,
                        icon: item.group.icon,
                        buttonStyle: item.group.buttonStyle,
                        isActive: item.group.isActive,
                        isDisabled: item.group.isDisabled,
                    },
                    () => handleGroupPress(item.group),
                    {
                        anchorGroupKey: item.group.key,
                        disclosure: item.group.disclosure,
                        expanded: item.group.isOpen,
                    }
                );
            }

            return renderButton(item.button, () => handleButtonPress(item.button));
        });

    return (
        <View
            ref={rootRef}
            testID={'editor-toolbar-root'}
            collapsable={false}
            onLayout={handleToolbarLayout}
            style={[
                styles.container,
                !resolvedShowTopBorder && styles.containerWithoutTopBorder,
                {
                    minHeight: resolvedToolbarHeight,
                    paddingVertical: resolvedToolbarPaddingV,
                },
                theme?.backgroundColor != null ? { backgroundColor: theme.backgroundColor } : null,
                theme?.borderColor != null
                    ? resolvedShowTopBorder
                        ? { borderTopColor: theme.borderColor }
                        : null
                    : null,
                theme?.borderWidth != null
                    ? resolvedShowTopBorder
                        ? { borderTopWidth: theme.borderWidth }
                        : null
                    : null,
                {
                    borderRadius: theme?.borderRadius ?? TOOLBAR_RADIUS,
                },
            ]}
        >
            <View style={styles.toolbarRow}>
                {startItems.length > 0 ? (
                    <View style={[ styles.fixedSection, styles.startFixedSection ]}>
                        {renderToolbarItems(startItems)}
                    </View>
                ) : null}
                {shouldRenderMentionSuggestions && mentionState != null ? (
                    <ScrollView
                        testID={'editor-toolbar-mention-suggestions'}
                        horizontal
                        showsHorizontalScrollIndicator={false}
                        style={[
                            styles.scrollSection,
                            styles.mentionSuggestionsScroll,
                            {
                                backgroundColor:
                                    mentionState.theme?.suggestions?.backgroundColor ??
                                    'transparent',
                                borderColor:
                                    mentionState.theme?.suggestions?.borderColor ?? 'transparent',
                                borderWidth: mentionState.theme?.suggestions?.borderWidth ?? 0,
                                borderRadius: mentionState.theme?.suggestions?.borderRadius ?? 0,
                            },
                            mentionState.theme?.suggestions?.shadowColor != null
                                ? {
                                    shadowColor: mentionState.theme.suggestions.shadowColor,
                                    shadowOpacity: 0.14,
                                    shadowRadius: 12,
                                    shadowOffset: { width: 0, height: 4 },
                                    elevation: 8,
                                }
                                : null,
                        ]}
                        contentContainerStyle={styles.mentionSuggestionsContent}
                        keyboardShouldPersistTaps={'always'}
                    >
                        {mentionState.suggestions.map(suggestion => {
                            const label = resolveMentionSuggestionDisplayLabel(
                                suggestion,
                                mentionState.trigger
                            );

                            const optionTheme = (
                                mentionState.suggestionThemes?.[suggestion.key] ??
                                mentionState.theme
                            )?.suggestions?.option;

                            return (
                                <Pressable
                                    key={suggestion.key}
                                    testID={`editor-toolbar-mention-suggestion-${suggestion.key}`}
                                    accessibilityRole={'button'}
                                    accessibilityLabel={label}
                                    onPressIn={handleToolbarPressIn}
                                    onPressOut={handleToolbarPressOut}
                                    onPress={() => mentionState.onSelectSuggestion(suggestion)}
                                    style={({ pressed }) => [
                                        styles.mentionSuggestion,
                                        {
                                            backgroundColor: pressed
                                                ? (optionTheme?.highlightedBackgroundColor ??
                                                  'rgba(0, 122, 255, 0.12)')
                                                : (optionTheme?.backgroundColor ?? '#F2F2F7'),
                                            borderColor: optionTheme?.borderColor ?? 'transparent',
                                            borderWidth: optionTheme?.borderWidth ?? 0,
                                            borderRadius: optionTheme?.borderRadius ?? 12,
                                        },
                                    ]}
                                >
                                    {({ pressed }) => (
                                        <>
                                            <Text
                                                numberOfLines={1}
                                                style={[
                                                    styles.mentionSuggestionTitle,
                                                    {
                                                        fontWeight:
                                                            optionTheme?.fontWeight ?? '600',
                                                        color: pressed
                                                            ? (optionTheme?.highlightedTextColor ??
                                                              optionTheme?.textColor ??
                                                              '#000000')
                                                            : (optionTheme?.textColor ?? '#000000'),
                                                    },
                                                ]}
                                            >
                                                {label}
                                            </Text>
                                            {suggestion.subtitle ? (
                                                <Text
                                                    numberOfLines={1}
                                                    style={[
                                                        styles.mentionSuggestionSubtitle,
                                                        {
                                                            color:
                                                                optionTheme?.secondaryTextColor ??
                                                                '#8E8E93',
                                                        },
                                                    ]}
                                                >
                                                    {suggestion.subtitle}
                                                </Text>
                                            ) : null}
                                        </>
                                    )}
                                </Pressable>
                            );
                        })}
                    </ScrollView>
                ) : (
                    <ScrollView
                        horizontal
                        showsHorizontalScrollIndicator={false}
                        style={styles.scrollSection}
                        contentContainerStyle={styles.scrollContent}
                        keyboardShouldPersistTaps={'always'}
                        onScrollBeginDrag={() => setMenuState(null)}
                    >
                        {renderToolbarItems(scrollItems)}
                    </ScrollView>
                )}
                {endItems.length > 0 ? (
                    <View style={[ styles.fixedSection, styles.endFixedSection ]}>
                        {renderToolbarItems(endItems)}
                    </View>
                ) : null}
            </View>
            {!shouldRenderMentionSuggestions && menuState != null && menuGroup != null ? (
                <Modal
                    transparent
                    visible
                    animationType={'fade'}
                    onRequestClose={() => setMenuState(null)}
                >
                    <Pressable
                        accessible={false}
                        style={styles.menuBackdrop}
                        onPress={() => setMenuState(null)}
                    >
                        <View
                            ref={menuCardRef}
                            testID={'editor-toolbar-menu-card'}
                            collapsable={false}
                            onLayout={handleMenuLayout}
                            style={[
                                styles.menuCard,
                                resolveMenuFrame(
                                    menuState,
                                    menuGroup.menuLayout,
                                    menuGroup.children.length,
                                    windowWidth,
                                    Math.min(windowHeight, menuKeyboardTop ?? windowHeight)
                                ),
                                {
                                    backgroundColor: theme?.backgroundColor ?? TOOLBAR_BG,
                                    borderColor: theme?.borderColor ?? MENU_BORDER,
                                },
                            ]}
                        >
                            <ScrollView
                                alwaysBounceVertical={false}
                                keyboardShouldPersistTaps="always"
                                contentContainerStyle={
                                    menuGroup.menuLayout === 'palette'
                                        ? styles.palette
                                        : styles.menuList
                                }
                            >
                                {menuGroup.children.map(button => {
                                    const visuals = resolveButtonVisuals(button);

                                    if (button.swatchColor !== undefined) {
                                        return (
                                            <Pressable
                                                key={button.key}
                                                testID={'editor-toolbar-swatch'}
                                                onPressIn={handleToolbarPressIn}
                                                onPressOut={handleToolbarPressOut}
                                                onPress={() => handleButtonPress(button)}
                                                disabled={button.isDisabled}
                                                style={[
                                                    styles.swatch,
                                                    button.isActive && {
                                                        borderColor: swatchForegroundColor,
                                                    },
                                                    button.isDisabled && styles.swatchDisabled,
                                                ]}
                                                accessibilityRole={'button'}
                                                accessibilityLabel={button.label}
                                                accessibilityState={{
                                                    selected: button.isActive,
                                                    disabled: button.isDisabled,
                                                }}
                                            >
                                                {button.swatchColor === null ? (
                                                    <View
                                                        style={[
                                                            styles.swatchFill,
                                                            styles.swatchDefaultFill,
                                                            { borderColor: swatchForegroundColor },
                                                        ]}
                                                    >
                                                        <View
                                                            style={[
                                                                styles.swatchDefaultStroke,
                                                                {
                                                                    backgroundColor:
                                                                        swatchForegroundColor,
                                                                },
                                                            ]}
                                                        />
                                                    </View>
                                                ) : (
                                                    <View
                                                        style={[
                                                            styles.swatchFill,
                                                            { backgroundColor: button.swatchColor },
                                                        ]}
                                                    />
                                                )}
                                            </Pressable>
                                        );
                                    }

                                    return (
                                        <Pressable
                                            key={button.key}
                                            onPressIn={handleToolbarPressIn}
                                            onPressOut={handleToolbarPressOut}
                                            onPress={() => handleButtonPress(button)}
                                            disabled={button.isDisabled}
                                            style={({ pressed }) => [
                                                styles.menuItem,
                                                {
                                                    backgroundColor: visuals.backgroundColor,
                                                },
                                                pressed &&
                                                    !button.isDisabled && {
                                                        opacity: 0.75,
                                                    },
                                            ]}
                                            accessibilityRole={'button'}
                                            accessibilityLabel={button.label}
                                            accessibilityState={{
                                                selected: button.isActive,
                                                disabled: button.isDisabled,
                                            }}
                                        >
                                            <ToolbarIcon
                                                icon={button.icon}
                                                itemKey={button.key}
                                                isActive={button.isActive === true}
                                                isDisabled={button.isDisabled === true}
                                                renderToolbarIcon={renderToolbarIcon}
                                                color={visuals.color}
                                                size={visuals.iconSize}
                                            />
                                            <Text
                                                style={[styles.menuLabel, { color: visuals.color }]}
                                            >
                                                {button.label}
                                            </Text>
                                        </Pressable>
                                    );
                                })}
                            </ScrollView>
                        </View>
                    </Pressable>
                </Modal>
            ) : null}
        </View>
    );
}
