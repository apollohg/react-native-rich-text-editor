import './helpers/NativeEditorBridgeV2Fixture';
import { validRenderElement } from '../NativeEditorRenderNormalization';

it('accepts the container flag on block starts and rejects malformed values', () => {
    const callout = { type: 'blockStart', nodeType: 'callout', depth: 0 };

    expect(validRenderElement({ ...callout, isContainer: true })).toBe(true);
    expect(validRenderElement({ ...callout, isContainer: 'true' })).toBe(false);
});
