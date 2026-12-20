import type { EditorToolbarButtonStyle, EditorToolbarItem } from '../index';

const textButtonStyle: EditorToolbarButtonStyle = { width: 120, minWidth: 100 };

const textStyleMenu: EditorToolbarItem = {
    type: 'group',
    key: 'text-style',
    label: 'Text style',
    icon: { type: 'glyph', text: 'Normal' },
    presentation: 'menu',
    disclosure: 'down',
    iconSource: 'activeChild',
    buttonStyle: textButtonStyle,
    items: [
        {
            type: 'action',
            key: 'large',
            label: 'Large',
            icon: { type: 'glyph', text: 'L' },
            activeWhen: { mark: 'textStyle', attribute: 'size', value: 'large' },
        },
        {
            type: 'heading',
            level: 1,
            label: 'Heading 1',
            icon: { type: 'glyph', text: 'Heading 1' },
            buttonStyle: { minWidth: 100 },
        },
    ],
};

void textStyleMenu;

const invalidBinding: EditorToolbarItem = {
    type: 'action', key: 'custom', label: 'Custom', icon: { type: 'glyph', text: 'C' },
    // @ts-expect-error attribute matching accepts only JSON scalars
    activeWhen: { mark: 'textStyle', attribute: 'size', value: ['large'] },
};
void invalidBinding;

// @ts-expect-error toolbar button dimensions use numeric points
const percentageWidth: EditorToolbarButtonStyle = { width: '100%' };
void percentageWidth;

import type { EditorToolbarIcon, EditorToolbarIconRenderer, RichTextEditorProps } from '../index';

const imageIcon: EditorToolbarIcon = {
    type: 'image',
    source: { uri: 'file:///toolbar.png' },
    tintable: false,
    fallbackText: 'Image',
};
const renderToolbarIcon: EditorToolbarIconRenderer = ({
    icon,
    size,
    color,
    isActive,
    isDisabled,
    key,
}) => {
    void [icon, size, color, isActive, isDisabled, key];
    return undefined;
};
const inlineIcons: Pick<RichTextEditorProps, 'renderToolbarIcon'> = { renderToolbarIcon };
void [imageIcon, inlineIcons];
// @ts-expect-error URI sources must include a URI
const missingUri: EditorToolbarIcon = { type: 'image', source: { width: 24 } };
void missingUri;

const leafDisclosure: EditorToolbarItem = {
    type: 'action', key: 'custom', label: 'Custom', icon: imageIcon,
    // @ts-expect-error disclosure belongs to groups, not leaf actions
    disclosure: 'down',
};
void leafDisclosure;

import type { EditorToolbarTextColorSwatch, TextColorRequestContext } from '../index';

const textColorSwatches: readonly EditorToolbarTextColorSwatch[] = [
    { color: '#e53935', label: 'Red' },
    { color: 'rgb(30, 136, 229)', label: 'Blue' },
];

const textColorItem: EditorToolbarItem = {
    type: 'textColor',
    label: 'Text colour',
    icon: { type: 'default', id: 'textColor' },
    colors: textColorSwatches,
    defaultLabel: 'Default',
    placement: 'end',
    buttonStyle: textButtonStyle,
};

void textColorItem;

const groupedTextColor: EditorToolbarItem = {
    type: 'group',
    key: 'formatting',
    label: 'Formatting',
    icon: { type: 'glyph', text: 'F' },
    items: [
        // @ts-expect-error a text colour item opens its own palette and cannot sit inside a group
        { type: 'textColor', label: 'Text colour', icon: { type: 'default', id: 'textColor' } },
    ],
};

void groupedTextColor;

// @ts-expect-error every swatch needs an accessible label
const unlabelledSwatch: EditorToolbarTextColorSwatch = { color: '#e53935' };
void unlabelledSwatch;

const onRequestTextColor: NonNullable<RichTextEditorProps['onRequestTextColor']> = (
    context: TextColorRequestContext
) => {
    const current: string | undefined = context.color;
    void current;
    context.setColor('#e53935');
    context.unsetColor();
};

void onRequestTextColor;
