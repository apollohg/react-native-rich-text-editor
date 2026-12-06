import assert from 'node:assert/strict';
import test from 'node:test';
import * as Y from 'yjs';
import {
    EMPTY_STATE_VECTOR_BASE64,
    call,
    exchangeUntilIdle,
    seedFrom,
    snapshot,
    tableFixture,
    withPeers,
} from '../controller.js';
import type { Peer } from '../peer-protocol.js';
import {
    PARAGRAPH_NODE,
    TABLE_NODE,
    TIPTAP_CELL_NODE,
    TIPTAP_ROW_NODE,
    cellAnchors,
} from '../table-schema.js';

const COLLABORATION_FRAGMENT_NAME = 'prosemirror';
const LIB0_INTEGER_WIRE_TYPE = 125;
const COLSPAN_ATTRIBUTE = 'colspan';
const SPAN_ATTRIBUTES: readonly string[] = [COLSPAN_ATTRIBUTE, 'rowspan'];
const MERGED_COLSPAN = 2;
const TABLE_START = 0;
const LEFT_CELL = 0;
const RIGHT_CELL = 1;
const FIRST_CHILD = 0;

type WrittenAttribute = {
    key: string;
    value: unknown;
    wireType: number | undefined;
};

function wireTypeRecordingDecoder(wireTypes: number[]): typeof Y.UpdateDecoderV1 {
    return class extends Y.UpdateDecoderV1 {
        override readAny(): unknown {
            wireTypes.push(this.restDecoder.arr[this.restDecoder.pos] as number);
            return super.readAny();
        }
    };
}

function mirrorOf(updateBase64: string): Y.Doc {
    const mirror = new Y.Doc();
    Y.applyUpdate(mirror, Buffer.from(updateBase64, 'base64'));
    return mirror;
}

function writtenAttributes(
    updateBase64: string,
    mirror: Y.Doc,
    keys: readonly string[],
): WrittenAttribute[] {
    const wireTypes: number[] = [];
    const { structs } = Y.decodeUpdateV2(
        Buffer.from(updateBase64, 'base64'),
        wireTypeRecordingDecoder(wireTypes),
    );
    let next = 0;
    const written: WrittenAttribute[] = [];
    for (const struct of structs) {
        if (!(struct instanceof Y.Item) || !(struct.content instanceof Y.ContentAny)) {
            continue;
        }
        const key = struct.parentSub ?? Y.getItem(mirror.store, struct.id).parentSub;
        for (const value of struct.content.arr) {
            const wireType = wireTypes[next];
            next += 1;
            if (key !== null && keys.includes(key)) {
                written.push({ key, value, wireType });
            }
        }
    }
    assert.equal(
        next,
        wireTypes.length,
        `every lib0 value in the update belongs to a ContentAny item: ${JSON.stringify(wireTypes)}`,
    );
    return written;
}

async function updateSince(peer: Peer, stateVectorBase64: string): Promise<string> {
    const diff = await call(peer, 'stateDiff', { stateVectorBase64 });
    const updateBase64 = diff['updateBase64'];
    assert.equal(typeof updateBase64, 'string');
    return updateBase64 as string;
}

function twoCellTable(): Record<string, unknown> {
    const cell = (text: string): Record<string, unknown> => ({
        type: TIPTAP_CELL_NODE,
        attrs: { colspan: 1, rowspan: 1, colwidth: null },
        content: [{ type: PARAGRAPH_NODE, content: [{ type: 'text', text }] }],
    });
    return {
        type: TABLE_NODE,
        content: [{ type: TIPTAP_ROW_NODE, content: [cell('a'), cell('b')] }],
    };
}

function anchorAt(anchors: readonly number[], index: number): number {
    const anchor = anchors[index];
    if (anchor === undefined) {
        throw new Error(`the two-cell table exposes no cell anchor ${index}`);
    }
    return anchor;
}

function firstChildElement(parent: Y.XmlFragment | Y.XmlElement, label: string): Y.XmlElement {
    const child = parent.toArray()[FIRST_CHILD];
    if (!(child instanceof Y.XmlElement)) {
        throw new Error(`the mirrored document carried no ${label} element`);
    }
    return child;
}

function mirroredFirstCellColspan(mirror: Y.Doc): unknown {
    const fragment = mirror.getXmlFragment(COLLABORATION_FRAGMENT_NAME);
    const row = firstChildElement(firstChildElement(fragment, 'table'), 'row');
    return firstChildElement(row, 'cell').getAttribute(COLSPAN_ATTRIBUTE);
}

function webFirstCellColspan(documentJson: Record<string, unknown> | null): unknown {
    const table = (documentJson?.['content'] as Record<string, unknown>[] | undefined)?.find(
        (node) => node['type'] === TABLE_NODE,
    );
    const row = (table?.['content'] as Record<string, unknown>[] | undefined)?.[FIRST_CHILD];
    const cell = (row?.['content'] as Record<string, unknown>[] | undefined)?.[FIRST_CHILD];
    return (cell?.['attrs'] as Record<string, unknown> | undefined)?.[COLSPAN_ATTRIBUTE];
}

test('a native whole-number attribute reaches Tiptap with the wire type Tiptap writes', async () => {
    await withPeers(['tiptap', 'rust'] as const, async ([web, native]) => {
        await seedFrom(web, [native]);
        const table = twoCellTable();
        await call(web, 'command', { type: 'insertNode', node: table });
        await exchangeUntilIdle([web, native]);

        const tiptapState = await updateSince(web, EMPTY_STATE_VECTOR_BASE64);
        const tiptapWritten = writtenAttributes(tiptapState, mirrorOf(tiptapState), SPAN_ATTRIBUTES);
        console.log('Tiptap-written span attributes', JSON.stringify(tiptapWritten));
        assert.ok(tiptapWritten.length > 0, 'the Tiptap peer wrote span attributes of its own');
        const tiptapWireTypes = [...new Set(tiptapWritten.map((entry) => entry.wireType))];
        assert.deepEqual(
            tiptapWireTypes,
            [LIB0_INTEGER_WIRE_TYPE],
            'Tiptap writes whole-number span attributes as lib0 integers',
        );

        const beforeMerge = (await snapshot(native)).stateVectorBase64;
        const anchors = cellAnchors(table, TABLE_START);
        await call(native, 'command', {
            type: 'mergeTableCells',
            at: anchorAt(anchors, LEFT_CELL),
            head: anchorAt(anchors, RIGHT_CELL),
        });
        await exchangeUntilIdle([web, native]);

        const mirror = mirrorOf(await updateSince(native, EMPTY_STATE_VECTOR_BASE64));
        const nativeWritten = writtenAttributes(
            await updateSince(native, beforeMerge),
            mirror,
            SPAN_ATTRIBUTES,
        );
        console.log('native-written span attributes', JSON.stringify(nativeWritten));
        assert.ok(
            nativeWritten.some(
                (entry) => entry.key === COLSPAN_ATTRIBUTE && entry.value === MERGED_COLSPAN,
            ),
            'the native merge wrote the merged colspan',
        );
        for (const entry of nativeWritten) {
            assert.equal(
                entry.wireType,
                tiptapWireTypes[0],
                `native ${entry.key}=${String(entry.value)} must use Tiptap's wire type`,
            );
        }
        const mirroredColspan = mirroredFirstCellColspan(mirror);
        assert.equal(
            typeof mirroredColspan,
            'number',
            `yjs must read the native colspan as a number, not ${typeof mirroredColspan}`,
        );
        assert.equal(mirroredColspan, MERGED_COLSPAN);
        assert.equal(
            webFirstCellColspan((await snapshot(web)).documentJson),
            MERGED_COLSPAN,
            'the Tiptap peer reads the native merged colspan as the number 2',
        );
    }, tableFixture('tiptap'));
});
