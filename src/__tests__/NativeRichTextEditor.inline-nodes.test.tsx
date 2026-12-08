import './helpers/NativeRichTextEditorFixture';
import {
    mockNativeModule,
    v2Runtime,
    V2_INITIAL_DOC,
    createV2LocalHandle,
    createV2RoomHandle,
    counterAtomDefinition,
    atomBlock,
    installAtomRenderSource,
} from './helpers/NativeRichTextEditorFixture';

import { createRef } from 'react';
import { render, act } from '@testing-library/react-native';
import { NativeRichTextEditor } from '../NativeRichTextEditor';
import { type NativeEditorDocumentHandle } from '../NativeEditorBridge';
import { type NativeEditorErrorBase } from '../NativeEditorBoundaryError';
import { AtomUpdateAttrsError } from '../atomInstances';
import {
    EditorNodeUpdateError,
    InlineNodeUpdateError,
    type EditorNodeUpdateErrorCode,
} from '../nodeUpdateErrors';
import { type RichTextEditorInlineNodePressEvent } from '../inlineNodes';
import { type RichTextEditorProps, type RichTextEditorRef } from '../RichTextEditorTypes';
import { type NativeInlineNodePressEvent } from '../RichTextEditorNativeTypes';

const TAG_NODE_TYPE = 'tag';
const TAG_DOC_POS = 3;
const TAG_ATTRS_JSON = '{"id":7}';
const TAG_TEXT = 'xy';
const PRESS_DOCUMENT_REVISION = '12';

type InlineNodePressHandler = jest.Mock<void, [RichTextEditorInlineNodePressEvent]>;

function renderPressableEditor(
    handle: NativeEditorDocumentHandle,
    props: Partial<RichTextEditorProps> = {}
) {
    const ref = createRef<RichTextEditorRef>();
    const onPressInlineNode: InlineNodePressHandler = jest.fn();

    const view = render(
        <NativeRichTextEditor
            ref={ref}
            documentHandle={handle}
            onPressInlineNode={onPressInlineNode}
            {...props}
        />
    );

    return { ref, view, onPressInlineNode };
}

function fireInlineNodePress(
    view: ReturnType<typeof render>,
    nativeEvent: NativeInlineNodePressEvent
): void {
    act(() => {
        view.getByTestId('native-editor-view').props.onInlineNodePress({ nativeEvent });
    });
}

function pressTag(
    view: ReturnType<typeof render>,
    handle: NativeEditorDocumentHandle,
    onPressInlineNode: InlineNodePressHandler
): RichTextEditorInlineNodePressEvent {
    fireInlineNodePress(view, {
        editorId: handle.editorId,
        nodeType: TAG_NODE_TYPE,
        docPos: TAG_DOC_POS,
        attrsJson: TAG_ATTRS_JSON,
        text: TAG_TEXT,
        documentRevision: handle.bridge.getState().documentRevision,
    });

    const event = onPressInlineNode.mock.calls.at(-1)?.[0];

    if (event == null) {
        throw new Error('The inline node press did not reach onPressInlineNode');
    }

    return event;
}

async function settle(update: () => Promise<void>): Promise<PromiseSettledResult<void>> {
    let settled: PromiseSettledResult<void> | undefined;

    await act(async() => {
        [ settled ] = await Promise.allSettled([ update() ]);
    });

    return settled!;
}

function expectInlineNodeUpdateError(
    settled: PromiseSettledResult<void>,
    code: EditorNodeUpdateErrorCode
): void {
    expect(settled).toMatchObject({
        status: 'rejected',
        reason: { name: 'InlineNodeUpdateError', code },
    });

    const reason: unknown = settled.status === 'rejected' ? settled.reason : null;

    expect(reason).toBeInstanceOf(InlineNodeUpdateError);
    expect(reason).toBeInstanceOf(EditorNodeUpdateError);
    expect(reason).not.toBeInstanceOf(AtomUpdateAttrsError);
}

function transactionResult(documentRevision: string) {
    return {
        value: JSON.stringify({
            type: 'transaction',
            changed: true,
            documentRevision,
            stateRevision: '2',
            canUndo: true,
            canRedo: false,
        }),
        error: null,
    };
}

describe('NativeRichTextEditor inline content nodes', () => {
    it('passes inlineNodePressEnabled only when a handler is set', () => {
        const handle = createV2LocalHandle(V2_INITIAL_DOC);
        const view = render(<NativeRichTextEditor documentHandle={handle} />);
        const nativeView = () => view.getByTestId('native-editor-view');

        expect(nativeView().props.inlineNodePressEnabled).toBe(false);

        view.rerender(<NativeRichTextEditor documentHandle={handle} onPressInlineNode={jest.fn()} />);
        expect(nativeView().props.inlineNodePressEnabled).toBe(true);

        view.rerender(<NativeRichTextEditor documentHandle={handle} />);
        expect(nativeView().props.inlineNodePressEnabled).toBe(false);

        handle.destroy();
    });

    it('delivers a parsed press event with the document version', () => {
        const handle = createV2LocalHandle(V2_INITIAL_DOC);
        const { view, onPressInlineNode } = renderPressableEditor(handle);

        fireInlineNodePress(view, {
            editorId: handle.editorId,
            nodeType: TAG_NODE_TYPE,
            docPos: TAG_DOC_POS,
            attrsJson: TAG_ATTRS_JSON,
            text: TAG_TEXT,
            documentRevision: PRESS_DOCUMENT_REVISION,
        });

        expect(onPressInlineNode.mock.calls).toEqual([
            [
                {
                    nodeType: TAG_NODE_TYPE,
                    docPos: TAG_DOC_POS,
                    attrs: { id: 7 },
                    text: TAG_TEXT,
                    documentVersion: PRESS_DOCUMENT_REVISION,
                },
            ],
        ]);

        handle.destroy();
    });

    it('drops a press sent by another editor instance', () => {
        const handle = createV2LocalHandle(V2_INITIAL_DOC);
        const otherHandle = createV2LocalHandle(V2_INITIAL_DOC);
        const { view, onPressInlineNode } = renderPressableEditor(handle);

        fireInlineNodePress(view, {
            editorId: otherHandle.editorId,
            nodeType: TAG_NODE_TYPE,
            docPos: TAG_DOC_POS,
            attrsJson: TAG_ATTRS_JSON,
            text: TAG_TEXT,
            documentRevision: PRESS_DOCUMENT_REVISION,
        });

        expect(onPressInlineNode.mock.calls).toEqual([]);

        handle.destroy();
        otherHandle.destroy();
    });

    it.each([ '[1]', 'null', '"tag"', '{' ])(
        'reports invalid attrs %s and does not call the handler',
        attrsJson => {
            const handle = createV2LocalHandle(V2_INITIAL_DOC);
            const errors: NativeEditorErrorBase[] = [];
            handle.addErrorListener(error => errors.push(error));
            const { view, onPressInlineNode } = renderPressableEditor(handle);

            fireInlineNodePress(view, {
                editorId: handle.editorId,
                nodeType: TAG_NODE_TYPE,
                docPos: TAG_DOC_POS,
                attrsJson,
                text: TAG_TEXT,
                documentRevision: PRESS_DOCUMENT_REVISION,
            });

            expect(onPressInlineNode.mock.calls).toEqual([]);

            expect(errors.map(error => ({ domain: error.domain, code: error.code }))).toEqual([
                { domain: 'operation', code: 'INVALID_INLINE_NODE_ATTRIBUTES' },
            ]);

            handle.destroy();
        }
    );

    it('updateInlineNode sends one command guarded by the event\'s document version', async() => {
        const handle = createV2LocalHandle(V2_INITIAL_DOC);
        const onLocalCommit = jest.fn();
        const { ref, view, onPressInlineNode } = renderPressableEditor(handle, { onLocalCommit });
        const event = pressTag(view, handle, onPressInlineNode);
        const applyCommand = jest.spyOn(handle.bridge, 'applyCommand');

        mockNativeModule.editorV2ApplyCommand.mockImplementationOnce(() =>
            transactionResult(event.documentVersion));

        const settled = await settle(() =>
            ref.current!.updateInlineNode(event, { attrs: { id: 9 }, text: 'new' }));

        expect(settled).toEqual({ status: 'fulfilled', value: undefined });

        expect(applyCommand.mock.calls).toEqual([
            [
                {
                    baseDocumentRevision: event.documentVersion,
                    command: {
                        type: 'updateInlineNode',
                        docPos: TAG_DOC_POS,
                        nodeType: TAG_NODE_TYPE,
                        attrs: { id: 9 },
                        text: 'new',
                    },
                },
            ],
        ]);

        expect(
            JSON.parse(mockNativeModule.editorV2ApplyCommand.mock.calls.at(-1)![1] as string)
        ).toMatchObject({
            baseDocumentRevision: event.documentVersion,
            command: {
                type: 'updateInlineNode',
                docPos: TAG_DOC_POS,
                nodeType: TAG_NODE_TYPE,
                attrs: { id: 9 },
                text: 'new',
            },
        });

        expect(onLocalCommit).toHaveBeenCalledTimes(1);

        handle.destroy();
    });

    it('updateInlineNode rejects with stale-revision when the document moved on', async() => {
        const handle = createV2LocalHandle(V2_INITIAL_DOC);
        const onDocumentChange = jest.fn();
        const { ref, view, onPressInlineNode } = renderPressableEditor(handle, { onDocumentChange });
        const event = pressTag(view, handle, onPressInlineNode);

        v2Runtime.module.editorV2ApplyInput(
            handle.editorId,
            JSON.stringify({
                version: 1,
                requestId: '1',
                baseDocumentRevision: event.documentVersion,
                text: '!',
            })
        );

        const movedRevision = handle.bridge.getState().documentRevision;

        expect(movedRevision).not.toBe(event.documentVersion);

        const settled = await settle(() =>
            ref.current!.updateInlineNode(event, { text: 'new' }));

        expectInlineNodeUpdateError(settled, 'stale-revision');

        expect(onDocumentChange.mock.calls).toEqual([
            [ { documentRevision: movedRevision, origin: expect.any(String) } ],
        ]);

        handle.destroy();
    });

    it('updateInlineNode rejects with not-applicable when the node is gone', async() => {
        const handle = createV2LocalHandle(V2_INITIAL_DOC);
        const onLocalCommit = jest.fn();
        const { ref, view, onPressInlineNode } = renderPressableEditor(handle, { onLocalCommit });
        const event = pressTag(view, handle, onPressInlineNode);

        mockNativeModule.editorV2ApplyCommand.mockImplementationOnce(() => ({
            value: JSON.stringify({ type: 'notApplicable' }),
            error: null,
        }));

        const settled = await settle(() =>
            ref.current!.updateInlineNode(event, { attrs: { id: 9 } }));

        expectInlineNodeUpdateError(settled, 'not-applicable');
        expect(onLocalCommit).not.toHaveBeenCalled();

        handle.destroy();
    });

    it('updateInlineNode rejects with not-ready before the editor is ready', async() => {
        const handle = createV2RoomHandle();
        const { ref, view } = renderPressableEditor(handle);

        expect(view.queryByTestId('native-editor-view')).toBeNull();

        const event: RichTextEditorInlineNodePressEvent = {
            nodeType: TAG_NODE_TYPE,
            docPos: TAG_DOC_POS,
            attrs: { id: 7 },
            text: TAG_TEXT,
            documentVersion: PRESS_DOCUMENT_REVISION,
        };

        const settled = await settle(() =>
            ref.current!.updateInlineNode(event, { text: 'new' }));

        expectInlineNodeUpdateError(settled, 'not-ready');

        handle.destroy();
    });

    it('updateInlineNode rejects with not-applicable when not editable', async() => {
        const handle = createV2LocalHandle(V2_INITIAL_DOC);
        const { ref, view, onPressInlineNode } = renderPressableEditor(handle, { editable: false });
        const event = pressTag(view, handle, onPressInlineNode);
        const applyCommand = jest.spyOn(handle.bridge, 'applyCommand');

        const settled = await settle(() =>
            ref.current!.updateInlineNode(event, { text: 'new' }));

        expectInlineNodeUpdateError(settled, 'not-applicable');
        expect(applyCommand).not.toHaveBeenCalled();

        handle.destroy();
    });

    it('AtomUpdateAttrsError is still an AtomUpdateAttrsError and an EditorNodeUpdateError', async() => {
        const { definition } = counterAtomDefinition();
        const handle = createV2LocalHandle(V2_INITIAL_DOC);
        installAtomRenderSource(() => ({ renderBlocks: atomBlock(), renderPatch: null }));

        const view = render(
            <NativeRichTextEditor documentHandle={handle} atoms={[ definition ]} editable={false} />
        );

        act(() => {
            view.getByTestId('native-editor-view').props.onAtomLayout({
                nativeEvent: { editorId: handle.editorId, width: 200 },
            });
        });

        const updateAttrs = view.getByTestId('counter-atom').props.atomProps.updateAttrs;
        const settled = await settle(() => updateAttrs({ title: 'blocked' }));

        expect(settled).toMatchObject({
            status: 'rejected',
            reason: { name: 'AtomUpdateAttrsError', code: 'not-applicable' },
        });

        const reason: unknown = settled.status === 'rejected' ? settled.reason : null;

        expect(reason).toBeInstanceOf(AtomUpdateAttrsError);
        expect(reason).toBeInstanceOf(EditorNodeUpdateError);
        expect(reason).not.toBeInstanceOf(InlineNodeUpdateError);

        handle.destroy();
    });
});
