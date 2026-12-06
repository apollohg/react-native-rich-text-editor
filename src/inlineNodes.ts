import { isPlainRecord } from './NativeEditorResultNormalization';

export const INVALID_INLINE_NODE_ATTRIBUTES_ERROR_CODE = 'INVALID_INLINE_NODE_ATTRIBUTES';

export const INVALID_INLINE_NODE_ATTRIBUTES_MESSAGE =
    'The inline node attributes are not a JSON object.';

export interface InlineNodePressEvent {
    nodeType: string;
    docPos: number;
    attrs: Record<string, unknown>;
    text: string;
}

export interface RichTextEditorInlineNodePressEvent extends InlineNodePressEvent {
    documentVersion: string;
}

export interface InlineNodeUpdate {
    attrs?: Record<string, unknown>;
    text?: string;
}

export function parseInlineNodeAttrsJson(attrsJson: string): Record<string, unknown> | null {
    let attrs: unknown;

    try {
        attrs = JSON.parse(attrsJson);
    } catch (error) {
        if (error instanceof SyntaxError) {
            return null;
        }

        throw error;
    }

    return isPlainRecord(attrs) ? attrs : null;
}
