import './helpers/NativeRichTextEditorFixture';
import {
    mockNativeModule,
    V2_INITIAL_DOC,
    createV2LocalHandle,
} from './helpers/NativeRichTextEditorFixture';
import { View } from 'react-native';
import { render, act, fireEvent } from '@testing-library/react-native';
import { NativeRichTextEditor } from '../NativeRichTextEditor';
import { TEXT_COLOR_TOOLBAR_ACTION_KEY } from '../RichTextEditorSerialization';
import type { EditorToolbarItem } from '../EditorToolbar';
import type { RichTextEditorProps, TextColorRequestContext } from '../RichTextEditorTypes';

const capturedSelection = require('./helpers/nativeQueuedSelectionProof.json') as {
    newerSelectionStateJson: string;
    newerSelectionPayload: { anchor: number; head: number; editorId: string; documentVersion: string; stateJson: string };
    selectionStateRevision: string;
};

const projection = JSON.parse(capturedSelection.newerSelectionStateJson) as {
    selection: Record<string, unknown>;
    activeState: {
        marks: Record<string, boolean>;
        markAttrs: Record<string, Record<string, unknown>>;
        allowedMarks: string[];
        commands: Record<string, boolean>;
    };
};

const TEXT_STYLE = 'textStyle';
const BUTTON_LABEL = 'Text colour';
const RED = '#ff0000ff';
const BLUE = '#1e88e5ff';
const CARET_OFFSET = 2;
const ICON = { type: 'default', id: 'textColor' } as const;

const paletteItem: EditorToolbarItem = {
    type: 'textColor',
    key: 'colour',
    label: BUTTON_LABEL,
    icon: ICON,
    colors: [
        { color: 'red', label: 'Red' },
        { color: '#1e88e5', label: 'Blue' },
    ],
    defaultLabel: 'Default',
};

function activeStateWithColour(color: string | null, textStyleAllowed: boolean) {
    const otherAllowedMarks = projection.activeState.allowedMarks.filter(mark => mark !== TEXT_STYLE);

    return {
        ...projection.activeState,
        commands: { ...projection.activeState.commands, setTextColor: textStyleAllowed },
        allowedMarks: textStyleAllowed ? [ ...otherAllowedMarks, TEXT_STYLE ] : otherAllowedMarks,
        marks: { ...projection.activeState.marks, [TEXT_STYLE]: color != null },
        markAttrs: {
            ...projection.activeState.markAttrs,
            ...(color == null ? {} : { [TEXT_STYLE]: { color } }),
        },
    };
}

function renderEditor(props: Partial<RichTextEditorProps> & { toolbarItems: readonly EditorToolbarItem[] }) {
    const handle = createV2LocalHandle(V2_INITIAL_DOC);
    const rendered = render(<NativeRichTextEditor documentHandle={handle} {...props} />);
    let stateRevision = BigInt(capturedSelection.selectionStateRevision);
    const view = () => rendered.getByTestId('native-editor-view');

    const selectWithColour = (color: string | null, textStyleAllowed = true) => {
        stateRevision += 1n;

        act(() => {
            view().props.onSelectionChange({
                nativeEvent: {
                    ...capturedSelection.newerSelectionPayload,
                    editorId: handle.editorId,
                    anchor: CARET_OFFSET,
                    head: CARET_OFFSET,
                    stateJson: JSON.stringify({
                        ...projection,
                        stateRevision: String(stateRevision),
                        activeState: activeStateWithColour(color, textStyleAllowed),
                        selection: {
                            ...projection.selection,
                            anchor: CARET_OFFSET,
                            head: CARET_OFFSET,
                            anchorScalar: CARET_OFFSET - 1,
                            headScalar: CARET_OFFSET - 1,
                        },
                    }),
                },
            });
        });
    };

    const serialisedItems = () => JSON.parse(view().props.toolbarItemsJson) as Record<string, unknown>[];

    const lastCommand = (): Record<string, unknown> => {
        const calls = mockNativeModule.editorV2ApplyCommand.mock.calls;
        const request = JSON.parse(calls[calls.length - 1][1] as string) as { command: Record<string, unknown> };

        return request.command;
    };

    return { handle, rendered, view, selectWithColour, serialisedItems, lastCommand };
}

describe('NativeRichTextEditor text colour toolbar item', () => {
    it('serialises the palette item as a palette menu group', () => {
        const editor = renderEditor({ toolbarItems: [ paletteItem ] });

        expect(editor.serialisedItems()).toEqual([
            {
                type: 'group',
                key: 'colour',
                label: BUTTON_LABEL,
                icon: ICON,
                presentation: 'menu',
                disclosure: 'none',
                menuLayout: 'palette',
                items: [
                    { type: 'textColor', color: RED, label: 'Red' },
                    { type: 'textColor', color: BLUE, label: 'Blue' },
                    { type: 'textColor', color: null, label: 'Default' },
                ],
            },
        ]);
        editor.handle.destroy();
    });

    it('keeps the serialised palette unchanged when the selection colour changes', () => {
        const editor = renderEditor({ toolbarItems: [ paletteItem ] });

        editor.selectWithColour(null);
        const before = editor.view().props.toolbarItemsJson as string;

        editor.selectWithColour(RED);
        editor.selectWithColour(BLUE);

        expect(editor.view().props.toolbarItemsJson).toBe(before);
        editor.handle.destroy();
    });

    it('serialises handler mode as the reserved action and tracks the active colour', () => {
        const onRequestTextColor = jest.fn();
        const editor = renderEditor({ toolbarItems: [ paletteItem ], onRequestTextColor });

        editor.selectWithColour(null);
        expect(editor.serialisedItems()).toEqual([
            {
                type: 'action',
                key: TEXT_COLOR_TOOLBAR_ACTION_KEY,
                label: BUTTON_LABEL,
                icon: ICON,
                isActive: false,
                isDisabled: false,
            },
        ]);

        editor.selectWithColour(RED);
        expect(editor.serialisedItems()[0]).toMatchObject({ isActive: true, isDisabled: false });

        editor.rendered.rerender(
            <NativeRichTextEditor
                documentHandle={editor.handle}
                toolbarItems={[ paletteItem ]}
                onRequestTextColor={onRequestTextColor}
                editable={false}
            />
        );
        expect(editor.serialisedItems()[0]).toMatchObject({ isDisabled: true });
        editor.handle.destroy();
    });

    it('disables the handler-mode action while textStyle is not allowed at the selection', () => {
        const editor = renderEditor({ toolbarItems: [ paletteItem ], onRequestTextColor: jest.fn() });
        const disabledStates: unknown[] = [];

        for (const textStyleAllowed of [ true, false, true ]) {
            editor.selectWithColour(null, textStyleAllowed);
            disabledStates.push(editor.serialisedItems()[0].isDisabled);
        }

        expect(disabledStates).toEqual([ false, true, false ]);
        editor.handle.destroy();
    });

    it('switches between the palette and the action when the handler is added or removed', () => {
        const toolbarItems = [ paletteItem ];
        const editor = renderEditor({ toolbarItems });
        const serialisedTypes: unknown[] = [ editor.serialisedItems()[0].type ];

        for (const onRequestTextColor of [ jest.fn(), undefined ]) {
            editor.rendered.rerender(
                <NativeRichTextEditor
                    documentHandle={editor.handle}
                    toolbarItems={toolbarItems}
                    onRequestTextColor={onRequestTextColor}
                />
            );
            serialisedTypes.push(editor.serialisedItems()[0].type);
        }

        expect(serialisedTypes).toEqual([ 'group', 'action', 'group' ]);
        editor.handle.destroy();
    });

    it('passes the colour, selection and working setters to onRequestTextColor', () => {
        const onRequestTextColor = jest.fn<void, [TextColorRequestContext]>();
        const editor = renderEditor({ toolbarItems: [ paletteItem ], onRequestTextColor });

        editor.selectWithColour(RED);

        act(() => {
            editor.view().props.onToolbarAction({
                nativeEvent: { key: TEXT_COLOR_TOOLBAR_ACTION_KEY, editorId: editor.handle.editorId },
            });
        });

        expect(onRequestTextColor).toHaveBeenCalledTimes(1);
        const context = onRequestTextColor.mock.calls[0][0];

        expect(context.color).toBe(RED);
        expect(context.selection).toEqual(expect.objectContaining({ type: 'text' }));

        act(() => context.setColor('#1e88e5'));
        expect(editor.lastCommand()).toEqual({
            type: 'setTextColor',
            color: BLUE,
        });

        const commandsBeforeInvalid = mockNativeModule.editorV2ApplyCommand.mock.calls.length;

        act(() => context.setColor('not-a-colour'));
        expect(mockNativeModule.editorV2ApplyCommand.mock.calls.length).toBe(commandsBeforeInvalid);

        act(() => context.unsetColor());
        expect(editor.lastCommand()).toEqual({ type: 'setTextColor', color: null });
        editor.handle.destroy();
    });

    it('serialises an item with nothing to show as a disabled action', () => {
        const editor = renderEditor({
            toolbarItems: [ { type: 'textColor', label: BUTTON_LABEL, icon: ICON } ],
        });

        expect(editor.serialisedItems()).toEqual([
            {
                type: 'action',
                key: TEXT_COLOR_TOOLBAR_ACTION_KEY,
                label: BUTTON_LABEL,
                icon: ICON,
                isActive: false,
                isDisabled: true,
            },
        ]);
        editor.handle.destroy();
    });

    it('applies a colour from the inline toolbar palette through the engine', () => {
        const measurement = jest
            .spyOn(View.prototype, 'measureInWindow')
            .mockImplementation(callback => callback(0, 0, 40, 32));

        const editor = renderEditor({ toolbarItems: [ paletteItem ], toolbarPlacement: 'inline' });

        editor.selectWithColour(null);
        fireEvent.press(editor.rendered.getByLabelText(BUTTON_LABEL));
        fireEvent.press(editor.rendered.getByLabelText('Blue'));

        expect(editor.lastCommand()).toEqual({
            type: 'setTextColor',
            color: BLUE,
        });

        fireEvent.press(editor.rendered.getByLabelText(BUTTON_LABEL));
        fireEvent.press(editor.rendered.getByLabelText('Default'));

        expect(editor.lastCommand()).toEqual({ type: 'setTextColor', color: null });
        measurement.mockRestore();
        editor.handle.destroy();
    });
});
