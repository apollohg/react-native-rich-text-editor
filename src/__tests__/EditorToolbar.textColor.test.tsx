import { renderToolbar } from './helpers/EditorToolbarFixture';
import { StyleSheet, View } from 'react-native';
import { fireEvent } from '@testing-library/react-native';
import type { ActiveState } from '../NativeEditorBridge';
import type { EditorToolbarItem } from '../EditorToolbar';

const BUTTON_LABEL = 'Text colour';
const SWATCH_TEST_ID = 'editor-toolbar-swatch';
const TEXT_STYLE = 'textStyle';
const RED = '#ff0000ff';
const BLUE = '#1e88e5ff';
const GREEN_OUTSIDE_PALETTE = '#00ff00ff';

const item: EditorToolbarItem = {
    type: 'textColor',
    key: 'colour',
    label: BUTTON_LABEL,
    icon: { type: 'default', id: 'textColor' },
    colors: [
        { color: 'red', label: 'Red' },
        { color: '#1e88e5', label: 'Blue' },
    ],
    defaultLabel: 'Default',
};

function colourState(color: string | null): Partial<ActiveState> {
    return {
        allowedMarks: [ TEXT_STYLE ],
        markAttrs: color == null ? {} : { [TEXT_STYLE]: { color } },
    };
}

function renderColourToolbar(
    activeState: Partial<ActiveState>,
    toolbarItem: EditorToolbarItem = item,
    onRequestTextColor?: () => void
) {
    const onSetTextColor = jest.fn();

    const rendered = renderToolbar({
        activeState,
        toolbarItems: [ toolbarItem ],
        onSetTextColor,
        onRequestTextColor,
    });

    return { ...rendered, onSetTextColor };
}

describe('text colour toolbar item', () => {
    let measurement: jest.SpyInstance;

    beforeEach(() => {
        measurement = jest
            .spyOn(View.prototype, 'measureInWindow')
            .mockImplementation(callback => callback(0, 0, 40, 32));
    });

    afterEach(() => {
        measurement.mockRestore();
    });

    const swatchLabels = (swatches: { props: { accessibilityLabel?: string } }[]) =>
        swatches.map(swatch => swatch.props.accessibilityLabel);

    const swatchSelection = (swatches: { props: { accessibilityState?: { selected?: boolean } } }[]) =>
        swatches.map(swatch => swatch.props.accessibilityState?.selected);

    it('opens a palette with one swatch per colour and the default swatch', () => {
        const { getByLabelText, getAllByTestId } = renderColourToolbar(colourState(null));

        fireEvent.press(getByLabelText(BUTTON_LABEL));

        expect(swatchLabels(getAllByTestId(SWATCH_TEST_ID))).toEqual([ 'Red', 'Blue', 'Default' ]);
    });

    it('marks the swatch that matches the selection, whatever spelling the item used', () => {
        const { getByLabelText, getAllByTestId } = renderColourToolbar(colourState(RED));

        expect(getByLabelText(BUTTON_LABEL).props.accessibilityState.selected).toBe(true);
        fireEvent.press(getByLabelText(BUTTON_LABEL));

        expect(swatchSelection(getAllByTestId(SWATCH_TEST_ID))).toEqual([ true, false, false ]);
    });

    it('keeps the button active and selects no swatch for a colour outside the palette', () => {
        const { getByLabelText, getAllByTestId } = renderColourToolbar(
            colourState(GREEN_OUTSIDE_PALETTE)
        );

        expect(getByLabelText(BUTTON_LABEL).props.accessibilityState.selected).toBe(true);
        fireEvent.press(getByLabelText(BUTTON_LABEL));

        expect(swatchSelection(getAllByTestId(SWATCH_TEST_ID))).toEqual([ false, false, false ]);
    });

    it('never marks the default swatch as selected', () => {
        const { getByLabelText, getAllByTestId } = renderColourToolbar(colourState(null));

        expect(getByLabelText(BUTTON_LABEL).props.accessibilityState.selected).toBe(false);
        fireEvent.press(getByLabelText(BUTTON_LABEL));

        expect(swatchSelection(getAllByTestId(SWATCH_TEST_ID))).toEqual([ false, false, false ]);
    });

    it('applies the colour in the engine form and closes the palette', () => {
        const { getByLabelText, queryAllByTestId, onSetTextColor } = renderColourToolbar(
            colourState(null)
        );

        fireEvent.press(getByLabelText(BUTTON_LABEL));
        fireEvent.press(getByLabelText('Blue'));

        expect(onSetTextColor.mock.calls).toEqual([ [ BLUE ] ]);
        expect(queryAllByTestId(SWATCH_TEST_ID)).toEqual([]);
    });

    it('removes the colour from the default swatch', () => {
        const { getByLabelText, onSetTextColor } = renderColourToolbar(colourState(RED));

        fireEvent.press(getByLabelText(BUTTON_LABEL));
        fireEvent.press(getByLabelText('Default'));

        expect(onSetTextColor.mock.calls).toEqual([ [ null ] ]);
    });

    it('is disabled when textStyle is not allowed', () => {
        const { getByLabelText, queryAllByTestId } = renderColourToolbar({ allowedMarks: [] });

        expect(getByLabelText(BUTTON_LABEL).props.accessibilityState.disabled).toBe(true);
        fireEvent.press(getByLabelText(BUTTON_LABEL));

        expect(queryAllByTestId(SWATCH_TEST_ID)).toEqual([]);
    });

    it('is disabled with nothing to show', () => {
        const { getByLabelText } = renderColourToolbar(colourState(null), {
            type: 'textColor',
            label: BUTTON_LABEL,
            icon: { type: 'default', id: 'textColor' },
        });

        expect(getByLabelText(BUTTON_LABEL).props.accessibilityState.disabled).toBe(true);
    });

    it('is omitted when the toolbar has no colour handler, like any item without a handler', () => {
        const { queryByLabelText } = renderToolbar({
            activeState: colourState(RED),
            toolbarItems: [ item ],
        });

        expect(queryByLabelText(BUTTON_LABEL)).toBeNull();
    });

    it('draws the selected ring and the default swatch in a colour that shows on the palette', () => {
        const surface = '#143f3c';
        const foreground = '#e8f4f1';

        const { getByLabelText, getByTestId } = renderToolbar({
            activeState: colourState(RED),
            toolbarItems: [ item ],
            onSetTextColor: jest.fn(),
            theme: {
                backgroundColor: surface,
                buttonColor: foreground,
                buttonActiveColor: surface,
                buttonActiveBackgroundColor: foreground,
            },
        });

        fireEvent.press(getByLabelText(BUTTON_LABEL));

        const cardColor = StyleSheet.flatten(getByTestId('editor-toolbar-menu-card').props.style).backgroundColor;
        const ringColor = StyleSheet.flatten(getByLabelText('Red').props.style).borderColor;

        const defaultSwatchColors = getByLabelText('Default')
            .findAll(node => typeof node.type === 'string' && node.props.style != null)
            .map(node => StyleSheet.flatten(node.props.style))
            .flatMap(style => [ style.borderColor, style.backgroundColor ])
            .filter(color => color != null && color !== 'transparent');

        expect(cardColor).toBe(surface);
        expect({ ringColor, defaultSwatchColors }).toEqual({
            ringColor: foreground,
            defaultSwatchColors: [ foreground, foreground ],
        });
    });

    it('drops a swatch whose colour is invalid', () => {
        const { getByLabelText, getAllByTestId } = renderColourToolbar(colourState(null), {
            ...item,
            type: 'textColor',
            colors: [
                { color: 'nope', label: 'Bad' },
                { color: 'red', label: 'Red' },
            ],
            defaultLabel: undefined,
        });

        fireEvent.press(getByLabelText(BUTTON_LABEL));

        expect(swatchLabels(getAllByTestId(SWATCH_TEST_ID))).toEqual([ 'Red' ]);
    });

    it('renders duplicate colours as separate selected swatches', () => {
        const { getByLabelText, getAllByTestId } = renderColourToolbar(colourState(RED), {
            ...item,
            type: 'textColor',
            colors: [
                { color: 'red', label: 'Red' },
                { color: '#f00', label: 'Also red' },
            ],
            defaultLabel: undefined,
        });

        fireEvent.press(getByLabelText(BUTTON_LABEL));
        const swatches = getAllByTestId(SWATCH_TEST_ID);

        expect(swatchLabels(swatches)).toEqual([ 'Red', 'Also red' ]);
        expect(swatchSelection(swatches)).toEqual([ true, true ]);
    });

    it('calls onRequestTextColor and opens no palette when the handler is set', () => {
        const onRequestTextColor = jest.fn();

        const { getByLabelText, queryAllByTestId, onSetTextColor } = renderColourToolbar(
            colourState(RED),
            item,
            onRequestTextColor
        );

        expect(getByLabelText(BUTTON_LABEL).props.accessibilityState.selected).toBe(true);
        fireEvent.press(getByLabelText(BUTTON_LABEL));

        expect(onRequestTextColor).toHaveBeenCalledTimes(1);
        expect(onSetTextColor).not.toHaveBeenCalled();
        expect(queryAllByTestId(SWATCH_TEST_ID)).toEqual([]);
    });
});
