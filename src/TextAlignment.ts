export const TEXT_ALIGN_VALUES = ['left', 'center', 'right', 'justify'] as const;

export type TextAlign = (typeof TEXT_ALIGN_VALUES)[number];

const SET_COMMAND = 'setTextAlign';
const SET_JUSTIFY_COMMAND = 'setTextAlignJustify';
const UNSET_COMMAND = 'unsetTextAlign';

export function textAlignCommandName(align: TextAlign | null): string {
    if (align === null) {
        return UNSET_COMMAND;
    }

    return align === 'justify' ? SET_JUSTIFY_COMMAND : SET_COMMAND;
}

export function isTextAlign(value: unknown): value is TextAlign {
    return typeof value === 'string' && TEXT_ALIGN_VALUES.some((align) => align === value);
}

export function isTextAlignState(value: unknown): value is TextAlign | 'mixed' | null {
    return value === null || value === 'mixed' || isTextAlign(value);
}
