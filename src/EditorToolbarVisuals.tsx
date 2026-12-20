import type { MentionSuggestion } from './addons';
import { useMemo, useState } from 'react';
import { Image, StyleSheet, Text, View } from 'react-native';
import { getNativeModule } from './NativeEditorNativeModule';
import {
    type EditorToolbarDefaultIconId,
    type EditorToolbarIcon,
    type EditorToolbarImageIcon,
    type EditorToolbarIconRenderer,
    type ToolbarButton,
    type ToolbarMenuLayout,
    type ToolbarMenuState,
} from './EditorToolbarTypes';
import { type EditorToolbarTheme } from './EditorTheme';
import { BUTTON_HIT } from './EditorToolbarRegistry';

export const BUTTON_VISIBLE = 32;
export const GROUP_DISCLOSURE_SIZE = 8;
export const GROUP_DISCLOSURE_GAP = 4;
export const GROUP_CONTENT_PADDING = 8;
const GROUP_CHEVRON_EDGE = 5;
const GROUP_CHEVRON_STROKE = 1.5;
const GROUP_CHEVRON_ROTATION = '45deg';
const GROUP_CHEVRON_UP_ROTATION = '225deg';

export const TOOLBAR_PADDING_H = 12;

export const TOOLBAR_PADDING_V = 4;

export const MAX_BUTTON_SIZE = 40;

export const BUTTON_HEIGHT_INSET = 4;

export const MENU_MARGIN = 8;

export const MENU_WIDTH = 192;

export const MENU_ROW_HEIGHT = 40;

export const MENU_VERTICAL_PADDING = 8;

export const SWATCH_SIZE = 32;

export const SWATCH_GAP = 12;

export const PALETTE_PADDING = 12;

const SWATCH_RING_WIDTH = 2;

const SWATCH_RING_GAP = 2;

const SWATCH_FILL_SIZE = SWATCH_SIZE - (SWATCH_RING_WIDTH + SWATCH_RING_GAP) * 2;

const SWATCH_OUTLINE_COLOR = 'rgba(0, 0, 0, 0.16)';

const SWATCH_DEFAULT_STROKE = 1.5;

const SWATCH_DEFAULT_STROKE_ROTATION = '-45deg';

const SWATCH_DISABLED_OPACITY = 0.4;

function resolveMenuHeight(layout: ToolbarMenuLayout, childCount: number, width: number): number {
    if (layout === 'list') {
        return childCount * MENU_ROW_HEIGHT + MENU_VERTICAL_PADDING * 2;
    }

    const contentWidth = width - PALETTE_PADDING * 2;
    const columns = Math.max(
        1,
        Math.floor((contentWidth + SWATCH_GAP) / (SWATCH_SIZE + SWATCH_GAP))
    );
    const rows = Math.ceil(childCount / columns);

    return rows * SWATCH_SIZE + Math.max(0, rows - 1) * SWATCH_GAP + PALETTE_PADDING * 2;
}

export function resolveMenuFrame(
    anchor: ToolbarMenuState,
    layout: ToolbarMenuLayout,
    childCount: number,
    windowWidth: number,
    visibleHeight: number
) {
    const width = Math.min(MENU_WIDTH, Math.max(0, windowWidth - MENU_MARGIN * 2));
    const left = Math.max(
        MENU_MARGIN,
        Math.min(anchor.x + anchor.width - width, windowWidth - width - MENU_MARGIN)
    );
    const border = StyleSheet.hairlineWidth * 2;
    const height = resolveMenuHeight(layout, childCount, width - border) + border;
    const bottom = visibleHeight - MENU_MARGIN;
    const below = anchor.y + anchor.height + MENU_MARGIN;
    const above = Math.min(bottom, anchor.y - MENU_MARGIN);
    const spaceAbove = above - MENU_MARGIN;
    const spaceBelow = bottom - below;
    const rowHeight = layout === 'palette' ? SWATCH_SIZE : MENU_ROW_HEIGHT;
    if (Math.max(spaceAbove, spaceBelow) < rowHeight + border) {
        return { width, left, top: MENU_MARGIN, maxHeight: Math.max(0, bottom - MENU_MARGIN) };
    }

    const openAbove = height > spaceBelow && spaceAbove > spaceBelow;
    const top = Math.max(MENU_MARGIN, openAbove ? above - height : below);
    const maxHeight = Math.max(0, (openAbove ? above : bottom) - top);

    return { width, left, top, maxHeight };
}

export const KEYBOARD_FRAME_REMEASURE_DELAYS_MS = [ 50, 150, 300 ] as const;

export const ACTIVE_BG = 'rgba(0, 122, 255, 0.12)';

export const ACTIVE_COLOR = '#007AFF';

export const DEFAULT_COLOR = '#666666';

export const DISABLED_COLOR = '#C7C7CC';

export const SEPARATOR_COLOR = '#E5E5EA';

export const TOOLBAR_BG = '#FFFFFF';

export const TOOLBAR_BORDER = '#E5E5EA';

export const TOOLBAR_RADIUS = 0;

export const BUTTON_RADIUS = 6;

export const MENU_BORDER = '#D1D1D6';

export const MENU_SHADOW = '#000000';

export const DEFAULT_GLYPH_ICONS: Record<EditorToolbarDefaultIconId, string> = {
    alignLeft: '⇤',
    alignCenter: '↔',
    alignRight: '⇥',
    alignJustify: '≡',
    alignReset: '↺',
    bold: 'B',
    italic: 'I',
    underline: 'U',
    strike: 'S',
    link: '🔗',
    image: '🖼',
    textColor: 'A',
    blockquote: '❝',
    h1: 'H1',
    h2: 'H2',
    h3: 'H3',
    h4: 'H4',
    h5: 'H5',
    h6: 'H6',
    paragraph: '¶',
    bulletList: '•≡',
    orderedList: '1.',
    indentList: '→',
    outdentList: '←',
    lineBreak: '↵',
    horizontalRule: ':',
    undo: '↩',
    redo: '↪',
};

export const DEFAULT_MATERIAL_DESIGN_ICONS: Partial<Record<EditorToolbarDefaultIconId, string>> = {
    alignLeft: 'format-align-left',
    alignCenter: 'format-align-center',
    alignRight: 'format-align-right',
    alignJustify: 'format-align-justify',
    alignReset: 'format-clear',
    bold: 'format-bold',
    italic: 'format-italic',
    underline: 'format-underline',
    strike: 'format-strikethrough-variant',
    link: 'link',
    image: 'image',
    textColor: 'format-color-text',
    h1: 'format-header-1',
    h2: 'format-header-2',
    h3: 'format-header-3',
    h4: 'format-header-4',
    h5: 'format-header-5',
    h6: 'format-header-6',
    paragraph: 'format-pilcrow',
    blockquote: 'format-quote-close',
    bulletList: 'format-list-bulleted',
    orderedList: 'format-list-numbered',
    indentList: 'format-indent-increase',
    outdentList: 'format-indent-decrease',
    lineBreak: 'keyboard-return',
    horizontalRule: 'minus',
    undo: 'undo',
    redo: 'redo',
};

export interface ToolbarMetrics {
    toolbarHeight: number;
    buttonHeight: number;
    paddingVertical: number;
}

export function resolveToolbarMetrics(theme: EditorToolbarTheme | undefined): ToolbarMetrics {
    const toolbarHeight = Math.max(theme?.height ?? BUTTON_VISIBLE + TOOLBAR_PADDING_V * 2, 1);

    const buttonHeight =
        theme?.height == null
            ? BUTTON_VISIBLE
            : Math.max(1, Math.min(MAX_BUTTON_SIZE, toolbarHeight - BUTTON_HEIGHT_INSET));

    const paddingVertical =
        theme?.height == null ? TOOLBAR_PADDING_V : Math.max(0, (toolbarHeight - buttonHeight) / 2);

    return { toolbarHeight, buttonHeight, paddingVertical };
}

export function resolveToolbarButtonVisuals(
    button: Pick<ToolbarButton, 'buttonStyle' | 'isActive' | 'isDisabled'>,
    theme: EditorToolbarTheme | undefined,
    buttonHeight: number
) {
    const activeColor = button.buttonStyle?.activeColor ?? theme?.buttonActiveColor ?? ACTIVE_COLOR;

    const defaultColor = button.buttonStyle?.color ?? theme?.buttonColor ?? DEFAULT_COLOR;

    const disabledColor =
        button.buttonStyle?.disabledColor ?? theme?.buttonDisabledColor ?? DISABLED_COLOR;

    const backgroundColor =
        button.buttonStyle?.backgroundColor ?? theme?.buttonBackgroundColor ?? 'transparent';

    const activeBackgroundColor =
        button.buttonStyle?.activeBackgroundColor ?? theme?.buttonActiveBackgroundColor ?? ACTIVE_BG;

    const disabledBackgroundColor =
        button.buttonStyle?.disabledBackgroundColor ??
        theme?.buttonDisabledBackgroundColor ??
        (button.isActive ? activeBackgroundColor : backgroundColor);

    const requestedIconSize = button.buttonStyle?.iconSize ?? theme?.buttonIconSize;
    const requestedWidth = button.buttonStyle?.width;
    const requestedMinWidth = button.buttonStyle?.minWidth;

    return {
        width:
            requestedWidth != null && Number.isFinite(requestedWidth) && requestedWidth > 0
                ? requestedWidth
                : BUTTON_HIT,
        minWidth:
            requestedMinWidth != null && Number.isFinite(requestedMinWidth) && requestedMinWidth > 0
                ? requestedMinWidth
                : undefined,
        color: button.isDisabled ? disabledColor : button.isActive ? activeColor : defaultColor,
        backgroundColor: button.isDisabled
            ? disabledBackgroundColor
            : button.isActive
                ? activeBackgroundColor
                : backgroundColor,
        iconSize:
            requestedIconSize != null && Number.isFinite(requestedIconSize) && requestedIconSize > 0
                ? Math.min(requestedIconSize, buttonHeight)
                : undefined,
        borderRadius: Math.max(
            0,
            button.buttonStyle?.borderRadius ?? theme?.buttonBorderRadius ?? BUTTON_RADIUS
        ),
    };
}

export function resolveMentionSuggestionDisplayLabel(
    suggestion: MentionSuggestion,
    trigger: string
): string {
    const label = suggestion.label?.trim() || suggestion.title;

    return trigger.length > 0 && !label.startsWith(trigger) ? `${trigger}${label}` : label;
}

export const DEFAULT_TOOLBAR_ICON_SIZE = 20;

function ToolbarImageIcon({
    icon,
    color,
    size,
}: {
    icon: EditorToolbarImageIcon;
    color: string;
    size: number;
}) {
    const [failed, setFailed] = useState(false);
    return failed ? (
        <Text style={[styles.iconText, { color, fontSize: size }]}>{icon.fallbackText ?? '?'}</Text>
    ) : (
        <Image
            source={icon.source}
            resizeMode="contain"
            style={{
                width: size,
                height: size,
                tintColor: icon.tintable === false ? undefined : color,
            }}
            onError={() => setFailed(true)}
        />
    );
}

export function ToolbarIcon({
    icon,
    color,
    size,
    itemKey,
    isActive,
    isDisabled,
    renderToolbarIcon,
}: {
    icon: EditorToolbarIcon;
    color: string;
    size?: number;
    itemKey: string;
    isActive: boolean;
    isDisabled: boolean;
    renderToolbarIcon?: EditorToolbarIconRenderer;
}) {
    const resolvedSize = size ?? DEFAULT_TOOLBAR_ICON_SIZE;
    const customIcon = renderToolbarIcon?.({
        icon,
        color,
        size: resolvedSize,
        key: itemKey,
        isActive,
        isDisabled,
    });
    const materialIconName = customIcon === undefined ? resolveMaterialIconName(icon) : undefined;
    const materialIcon = useMemo(() => {
        if (!materialIconName) return null;
        const nativeModule = getNativeModule();
        if (typeof nativeModule.getToolbarIcon !== 'function') {
            throw new Error(
                'NativeEditor.getToolbarIcon is unavailable. Rebuild the native app after upgrading the editor.'
            );
        }
        return nativeModule.getToolbarIcon(materialIconName);
    }, [materialIconName]);
    if (customIcon !== undefined) {
        return <View style={styles.iconContainer}>{customIcon}</View>;
    }
    if (icon.type === 'image') {
        return (
            <View style={styles.iconContainer}>
                <ToolbarImageIcon
                    key={JSON.stringify(icon.source)}
                    icon={icon}
                    color={color}
                    size={resolvedSize}
                />
            </View>
        );
    }
    if (materialIcon) {
        return (
            <View style={styles.iconContainer}>
                <Text
                    selectable={false}
                    allowFontScaling={false}
                    style={{
                        fontFamily: materialIcon.fontFamily,
                        fontSize: resolvedSize,
                        color,
                        fontWeight: 'normal',
                        fontStyle: 'normal',
                    }}
                >
                    {materialIcon.glyph}
                </Text>
            </View>
        );
    }
    const glyph = resolveGlyphText(icon) ?? '?';
    return (
        <View style={styles.iconContainer}>
            <Text style={[styles.iconText, size == null ? null : { fontSize: size }, { color }]}>
                {glyph}
            </Text>
        </View>
    );
}

export function resolveMaterialIconName(icon: EditorToolbarIcon): string | undefined {
    switch (icon.type) {
        case 'default':
            return DEFAULT_MATERIAL_DESIGN_ICONS[icon.id];
        case 'platform':
            return icon.android?.type === 'material' ? icon.android.name : undefined;
        case 'glyph':
        case 'image':
            return undefined;
    }
}

export function resolveGlyphText(icon: EditorToolbarIcon): string | undefined {
    switch (icon.type) {
        case 'default':
            return DEFAULT_GLYPH_ICONS[icon.id];
        case 'glyph':
            return icon.text;
        case 'platform':
        case 'image':
            return icon.fallbackText;
    }
}

export const styles = StyleSheet.create({
    container: {
        backgroundColor: TOOLBAR_BG,
        borderTopWidth: StyleSheet.hairlineWidth,
        borderTopColor: TOOLBAR_BORDER,
        paddingVertical: TOOLBAR_PADDING_V,
        overflow: 'hidden',
    },
    containerWithoutTopBorder: {
        borderTopWidth: 0,
    },
    scrollContent: {
        flexDirection: 'row',
        alignItems: 'center',
        paddingHorizontal: TOOLBAR_PADDING_H,
        minWidth: '100%',
    },
    mentionSuggestionsContent: {
        paddingHorizontal: 12,
        paddingVertical: 4,
        alignItems: 'center',
        minWidth: '100%',
    },
    mentionSuggestionsScroll: {
        overflow: 'hidden',
    },
    toolbarRow: {
        flexDirection: 'row',
        alignItems: 'center',
    },
    fixedSection: {
        flexDirection: 'row',
        alignItems: 'center',
        flexShrink: 0,
    },
    startFixedSection: {
        paddingStart: TOOLBAR_PADDING_H,
    },
    endFixedSection: {
        paddingEnd: TOOLBAR_PADDING_H,
    },
    scrollSection: {
        flex: 1,
        minWidth: 0,
    },
    mentionSuggestion: {
        minWidth: 88,
        minHeight: 40,
        marginRight: 8,
        paddingHorizontal: 12,
        paddingVertical: 8,
        justifyContent: 'center',
    },
    mentionSuggestionTitle: {
        fontSize: 14,
        fontWeight: '600',
    },
    mentionSuggestionSubtitle: {
        marginTop: 1,
        fontSize: 12,
    },
    buttonAnchor: {
        position: 'relative',
    },
    button: {
        flexDirection: 'row',
        width: BUTTON_HIT,
        height: BUTTON_VISIBLE,
        justifyContent: 'center',
        alignItems: 'center',
        borderRadius: BUTTON_RADIUS,
    },
    groupDisclosure: {
        marginStart: GROUP_DISCLOSURE_GAP,
        width: GROUP_DISCLOSURE_SIZE,
        height: GROUP_DISCLOSURE_SIZE,
        justifyContent: 'center',
        alignItems: 'center',
    },
    groupChevron: {
        width: GROUP_CHEVRON_EDGE,
        height: GROUP_CHEVRON_EDGE,
        borderBottomWidth: GROUP_CHEVRON_STROKE,
        borderRightWidth: GROUP_CHEVRON_STROKE,
        transform: [{ rotate: GROUP_CHEVRON_ROTATION }],
    },
    groupChevronUp: {
        transform: [{ rotate: GROUP_CHEVRON_UP_ROTATION }],
    },
    separator: {
        width: StyleSheet.hairlineWidth,
        height: 20,
        marginHorizontal: 4,
        backgroundColor: SEPARATOR_COLOR,
    },
    iconContainer: {
        justifyContent: 'center',
        alignItems: 'center',
    },
    iconText: {
        fontSize: 16,
        fontWeight: '600',
    },
    menuBackdrop: {
        flex: 1,
    },
    menuCard: {
        position: 'absolute',
        borderRadius: 14,
        borderWidth: StyleSheet.hairlineWidth,
        shadowColor: MENU_SHADOW,
        shadowOpacity: 0.16,
        shadowRadius: 18,
        shadowOffset: { width: 0, height: 8 },
        elevation: 10,
    },
    menuList: {
        paddingVertical: MENU_VERTICAL_PADDING,
    },
    palette: {
        flexDirection: 'row',
        flexWrap: 'wrap',
        gap: SWATCH_GAP,
        padding: PALETTE_PADDING,
    },
    swatch: {
        width: SWATCH_SIZE,
        height: SWATCH_SIZE,
        borderRadius: SWATCH_SIZE / 2,
        borderWidth: SWATCH_RING_WIDTH,
        borderColor: 'transparent',
        alignItems: 'center',
        justifyContent: 'center',
    },
    swatchDisabled: {
        opacity: SWATCH_DISABLED_OPACITY,
    },
    swatchFill: {
        width: SWATCH_FILL_SIZE,
        height: SWATCH_FILL_SIZE,
        borderRadius: SWATCH_FILL_SIZE / 2,
        borderWidth: StyleSheet.hairlineWidth,
        borderColor: SWATCH_OUTLINE_COLOR,
        alignItems: 'center',
        justifyContent: 'center',
        overflow: 'hidden',
    },
    swatchDefaultFill: {
        borderWidth: SWATCH_DEFAULT_STROKE,
    },
    swatchDefaultStroke: {
        width: SWATCH_FILL_SIZE,
        height: SWATCH_DEFAULT_STROKE,
        transform: [{ rotate: SWATCH_DEFAULT_STROKE_ROTATION }],
    },
    menuItem: {
        minHeight: MENU_ROW_HEIGHT,
        paddingHorizontal: 12,
        flexDirection: 'row',
        alignItems: 'center',
    },
    menuLabel: {
        flex: 1,
        marginLeft: 10,
        fontSize: 14,
        fontWeight: '500',
    },
});
