import { canonicalEditorColor } from './EditorStyleSheetNormalization';
import type { EditorToolbarTextColorSwatch } from './EditorToolbarTypes';
import type { ReadonlyActiveState } from './NativeEditorTypes';
import { COLOR_ATTRIBUTE, TEXT_STYLE_MARK_NAME } from './schemaPresets';

export const SET_TEXT_COLOR_COMMAND = 'setTextColor';

export interface ResolvedTextColorSwatch {
    color: string | null;
    label: string;
}

export function resolveTextColorSwatches(
    colors: readonly EditorToolbarTextColorSwatch[] | undefined,
    defaultLabel: string | undefined
): ResolvedTextColorSwatch[] {
    const swatches: ResolvedTextColorSwatch[] = [];

    for (const swatch of colors ?? []) {
        const color = canonicalEditorColor(swatch.color);

        if (color != null) {
            swatches.push({ color, label: swatch.label });
        }
    }

    if (defaultLabel != null) {
        swatches.push({ color: null, label: defaultLabel });
    }

    return swatches;
}

export function activeTextColor(activeState: Pick<ReadonlyActiveState, 'markAttrs'>): string | null {
    const color = activeState.markAttrs[TEXT_STYLE_MARK_NAME]?.[COLOR_ATTRIBUTE];

    return typeof color === 'string' ? color : null;
}

export function textColorItemKey(key: string | undefined, index: number): string {
    return key ?? `textColor:${index}`;
}
