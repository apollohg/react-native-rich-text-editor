import { canonicalEditorColor } from '../EditorStyleSheetNormalization';
import { activeTextColor } from '../TextColor';

describe('text colour conversion', () => {
    it.each([
        [ '#e53935', '#e53935ff' ],
        [ '#E53935', '#e53935ff' ],
        [ '#f00', '#ff0000ff' ],
        [ 'red', '#ff0000ff' ],
        [ 'rgb(229, 57, 53)', '#e53935ff' ],
        [ 'rgba(0, 0, 0, 0.5)', '#00000080' ],
        [ 'transparent', '#00000000' ],
    ])('converts %s to the engine form %s', (input, expected) => {
        expect(canonicalEditorColor(input)).toBe(expected);
    });

    it.each([ '', 'not-a-colour', '#12' ])('rejects %p', input => {
        expect(canonicalEditorColor(input)).toBeNull();
    });

    it('reads the active colour from mark attributes', () => {
        expect(activeTextColor({ markAttrs: { textStyle: { color: '#e53935ff' } } })).toBe(
            '#e53935ff'
        );
        expect(activeTextColor({ markAttrs: { textStyle: { color: null } } })).toBeNull();
        expect(activeTextColor({ markAttrs: {} })).toBeNull();
    });
});
