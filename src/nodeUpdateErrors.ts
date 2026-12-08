export type EditorNodeUpdateErrorCode =
    | 'not-applicable'
    | 'stale-revision'
    | 'not-ready'
    | 'engine-error';

export class EditorNodeUpdateError extends Error {
    readonly code: EditorNodeUpdateErrorCode;

    constructor(code: EditorNodeUpdateErrorCode, message: string) {
        super(message);
        this.name = 'EditorNodeUpdateError';
        this.code = code;
    }
}

export class InlineNodeUpdateError extends EditorNodeUpdateError {
    constructor(code: EditorNodeUpdateErrorCode, message: string) {
        super(code, message);
        this.name = 'InlineNodeUpdateError';
    }
}
