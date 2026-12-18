import { processColor } from 'react-native';
import type { EditorToolbarTextColorSwatch } from './EditorToolbarTypes';
import type { ReadonlyActiveState } from './NativeEditorTypes';
import { COLOR_ATTRIBUTE, TEXT_STYLE_MARK_NAME } from './schemaPresets';

const ALPHA_SHIFT = 24;

const RGB_MASK = 0xffffff;

const HEX_RADIX = 16;

const RGB_HEX_DIGITS = 6;

const ALPHA_HEX_DIGITS = 2;

export function canonicalTextColor(color: string): string | null {
    const processed = processColor(color);

    if (typeof processed !== 'number') {
        return null;
    }

    const argb = processed >>> 0;
    const rgb = (argb & RGB_MASK).toString(HEX_RADIX).padStart(RGB_HEX_DIGITS, '0');
    const alpha = (argb >>> ALPHA_SHIFT).toString(HEX_RADIX).padStart(ALPHA_HEX_DIGITS, '0');

    return `#${rgb}${alpha}`;
}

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
        const color = canonicalTextColor(swatch.color);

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
