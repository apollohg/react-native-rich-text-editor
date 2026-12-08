import type { NativeEditorDocumentHandle } from '../NativeEditorBridge';
import {
    type EditorNodeUpdateError,
    InlineNodeUpdateError,
    type EditorNodeUpdateErrorCode,
    type InlineNodePressEvent,
    type RichTextEditorInlineNodePressEvent,
    type RichTextEditorProps,
    type RichTextEditorRef,
} from '../index';

declare const documentHandle: NativeEditorDocumentHandle;
declare const editor: RichTextEditorRef;
declare const viewerPress: InlineNodePressEvent;

const editorProps: RichTextEditorProps = {
    documentHandle,
    onPressInlineNode: (event: RichTextEditorInlineNodePressEvent) => {
        const nodeType: string = event.nodeType;
        const docPos: number = event.docPos;
        const attrs: Record<string, unknown> = event.attrs;
        const text: string = event.text;
        const documentVersion: string = event.documentVersion;

        void [
            nodeType,
            docPos,
            attrs,
            text,
            documentVersion,
        ];

        const updated: Promise<void> = editor.updateInlineNode(event, {
            attrs: { id: 'apollo' },
            text: 'Project Apollo',
        });

        void updated.catch((error: unknown) => {
            if (error instanceof InlineNodeUpdateError) {
                const code: EditorNodeUpdateErrorCode = error.code;
                const shared: EditorNodeUpdateError = error;
                void [ code, shared ];
            }
        });

        void editor.updateInlineNode(event, { attrs: { id: 'apollo' } });
        void editor.updateInlineNode(event, { text: '' });
        // @ts-expect-error
        void editor.updateInlineNode(event, { text: 1 });
    },
};

void editorProps;

// @ts-expect-error
void editor.updateInlineNode(viewerPress, { text: 'Project Apollo' });
