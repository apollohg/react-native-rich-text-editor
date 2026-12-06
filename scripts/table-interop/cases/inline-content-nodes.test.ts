import assert from 'node:assert/strict';
import test from 'node:test';
import * as Y from 'yjs';
import { assertConverged, canonicalDocumentShape } from '../assertions.js';
import {
    EMPTY_STATE_VECTOR_BASE64,
    call,
    exchangeUntilIdle,
    paragraphFixture,
    seedFrom,
    snapshot,
    withPeers,
} from '../controller.js';
import { isRecord } from '../peer-protocol.js';
import type { JsonNode, Peer } from '../peer-protocol.js';

const TAG_NODE = 'tag';
const TAG_ID_ATTR = 'id';
const TAG_ID = 7;
const UPDATED_TAG_ID = 9;
const TEXT_BEFORE_NODE = 'ab';
const NODE_TEXT = 'xy';
const TEXT_AFTER_NODE = 'cd';
const UPDATED_NODE_TEXT = 'new';
const WEB_TEXT = 'q';
const NODE_POSITION = 3;
const INSIDE_NODE_TEXT = 5;
const AFTER_NODE = 7;
const NODE_TEXT_SPLIT = 1;
const TYPED_NODE_TEXT = `${NODE_TEXT.slice(0, NODE_TEXT_SPLIT)}${WEB_TEXT}${NODE_TEXT.slice(NODE_TEXT_SPLIT)}`;
const LIB0_INTEGER_WIRE_TYPE = 125;

function text(value: string): JsonNode {
    return { type: 'text', text: value };
}

function tag(id: number, value: string): JsonNode {
    return { type: TAG_NODE, attrs: { [TAG_ID_ATTR]: id }, content: [text(value)] };
}

function paragraph(content: JsonNode[]): JsonNode {
    return { type: 'paragraph', content };
}

function doc(blocks: JsonNode[]): JsonNode {
    return { type: 'doc', content: blocks };
}

function tagParagraph(id: number, nodeText: string): JsonNode {
    return paragraph([text(TEXT_BEFORE_NODE), tag(id, nodeText), text(TEXT_AFTER_NODE)]);
}

function tagDocument(id: number, nodeText: string): JsonNode {
    return doc([tagParagraph(id, nodeText)]);
}

const TAG_DOC = tagDocument(TAG_ID, NODE_TEXT);

async function documentOf(peer: Peer): Promise<unknown> {
    return canonicalDocumentShape((await snapshot(peer)).documentJson);
}

async function withTagDocument(body: (web: Peer, native: Peer) => Promise<void>): Promise<void> {
    await withPeers(
        ['tiptap', 'rust'] as const,
        async ([web, native]) => {
            await seedFrom(web, [native]);
            await call(web, 'command', {
                type: 'insertNode',
                node: tagParagraph(TAG_ID, NODE_TEXT),
            });
            await exchangeUntilIdle([web, native]);
            assert.deepEqual(
                await documentOf(web),
                canonicalDocumentShape(TAG_DOC),
                'the Tiptap peer did not author TAG_DOC',
            );
            await body(web, native);
        },
        paragraphFixture('tiptap'),
    );
}

type EncodedAttribute = { value: unknown; wireType: number };

function attributeKeyOf(item: Y.Item, items: Y.Item[]): string | null {
    if (item.parentSub !== null) {
        return item.parentSub;
    }
    const origin = item.origin;
    const overwritten =
        origin === null
            ? undefined
            : items.find(
                  (candidate) =>
                      candidate.id.client === origin.client &&
                      candidate.id.clock <= origin.clock &&
                      origin.clock < candidate.id.clock + candidate.length,
              );
    return overwritten === undefined ? null : attributeKeyOf(overwritten, items);
}

function encodedAttributes(updateBase64: string, key: string): EncodedAttribute[] {
    const wireTypes: number[] = [];
    class WireTypeRecordingDecoder extends Y.UpdateDecoderV1 {
        override readAny(): unknown {
            const wireType = this.restDecoder.arr[this.restDecoder.pos];
            if (wireType === undefined) {
                throw new Error('an encoded any value ended before its wire type');
            }
            wireTypes.push(wireType);
            return super.readAny();
        }
    }
    const { structs } = Y.decodeUpdateV2(
        Buffer.from(updateBase64, 'base64'),
        WireTypeRecordingDecoder,
    );
    const items = structs.filter((struct): struct is Y.Item => struct instanceof Y.Item);
    let consumed = 0;
    return items.flatMap((item) => {
        if (!(item.content instanceof Y.ContentAny)) {
            return [];
        }
        const values = item.content.arr;
        const valueWireTypes = wireTypes.slice(consumed, consumed + values.length);
        consumed += values.length;
        if (attributeKeyOf(item, items) !== key) {
            return [];
        }
        return values.map((value, index) => ({
            value,
            wireType: valueWireTypes[index] ?? Number.NaN,
        }));
    });
}

async function assertIntegerTagIdStoredBy(peer: Peer, id: number): Promise<void> {
    const diff = await call(peer, 'stateDiff', { stateVectorBase64: EMPTY_STATE_VECTOR_BASE64 });
    const attributes = encodedAttributes(String(diff['updateBase64']), TAG_ID_ATTR);
    assert.ok(
        attributes.some((attribute) => attribute.value === id),
        `the peer state carries no tag id ${id}: ${JSON.stringify(attributes)}`,
    );
    assert.deepEqual(
        attributes.filter((attribute) => attribute.wireType !== LIB0_INTEGER_WIRE_TYPE),
        [],
        `the peer stored tag ids with non-integer lib0 wire types (integer is ${LIB0_INTEGER_WIRE_TYPE}): ${JSON.stringify(attributes)}`,
    );
}

function tagNodesIn(node: unknown): JsonNode[] {
    if (!isRecord(node)) {
        return [];
    }
    const children = Array.isArray(node['content']) ? node['content'] : [];
    const nested = children.flatMap((child) => tagNodesIn(child));
    return node['type'] === TAG_NODE ? [node as JsonNode, ...nested] : nested;
}

function textOf(node: JsonNode): string {
    return (node.content ?? []).map((child) => child.text ?? '').join('');
}

test('tiptap node reaches the native peer unchanged', async () => {
    await withTagDocument(async (web, native) => {
        assert.deepEqual(
            await documentOf(native),
            canonicalDocumentShape(TAG_DOC),
            `the native peer did not receive TAG_DOC: ${JSON.stringify(await documentOf(native))}`,
        );
        await assertConverged([web, native]);
        await assertIntegerTagIdStoredBy(native, TAG_ID);
    });
});

test('native update reaches tiptap', async () => {
    await withTagDocument(async (web, native) => {
        await call(native, 'command', {
            type: 'updateInlineNode',
            docPos: NODE_POSITION,
            nodeType: TAG_NODE,
            attrs: { [TAG_ID_ATTR]: UPDATED_TAG_ID },
            text: UPDATED_NODE_TEXT,
        });
        await exchangeUntilIdle([web, native]);

        const webDocument = await documentOf(web);
        assert.deepEqual(
            webDocument,
            canonicalDocumentShape(tagDocument(UPDATED_TAG_ID, UPDATED_NODE_TEXT)),
            `the native update did not reach the Tiptap peer: ${JSON.stringify(webDocument)}`,
        );
        const [webTag] = tagNodesIn(webDocument);
        assert.ok(
            Number.isInteger(webTag?.attrs?.[TAG_ID_ATTR]),
            `the Tiptap peer read the tag id as ${JSON.stringify(webTag?.attrs)}`,
        );
        await assertConverged([web, native]);
        await assertIntegerTagIdStoredBy(native, UPDATED_TAG_ID);
    });
});

test('tiptap typing inside the node reaches the native peer', async () => {
    await withTagDocument(async (web, native) => {
        await call(web, 'command', { type: 'insertText', text: WEB_TEXT, at: INSIDE_NODE_TEXT });
        await exchangeUntilIdle([web, native]);

        const nativeDocument = await documentOf(native);
        assert.deepEqual(
            nativeDocument,
            canonicalDocumentShape(tagDocument(TAG_ID, TYPED_NODE_TEXT)),
            `the Tiptap edit did not land inside the native node: ${JSON.stringify(nativeDocument)}`,
        );
        await assertConverged([web, native]);
    });
});

test('concurrent native delete and tiptap edit converge', async () => {
    await withTagDocument(async (web, native) => {
        await call(native, 'command', { type: 'deleteBackward', at: AFTER_NODE });
        await call(web, 'command', { type: 'insertText', text: WEB_TEXT, at: INSIDE_NODE_TEXT });
        await exchangeUntilIdle([web, native]);

        await assertConverged([web, native]);
    });
});

test('native text update and concurrent tiptap typing inside the node both survive', async () => {
    await withTagDocument(async (web, native) => {
        await call(native, 'command', {
            type: 'updateInlineNode',
            docPos: NODE_POSITION,
            nodeType: TAG_NODE,
            text: UPDATED_NODE_TEXT,
        });
        await call(web, 'command', { type: 'insertText', text: WEB_TEXT, at: INSIDE_NODE_TEXT });
        await exchangeUntilIdle([web, native]);

        await assertConverged([web, native]);
        const tags = tagNodesIn(await documentOf(native));
        assert.equal(tags.length, 1, `the merge left ${tags.length} tag nodes`);
        const mergedText = textOf(tags[0] as JsonNode);
        assert.ok(
            mergedText.includes(UPDATED_NODE_TEXT) && mergedText.includes(WEB_TEXT),
            `the merged node text ${JSON.stringify(mergedText)} lost one of the concurrent edits`,
        );
    });
});

test('native split beside the node converges', async () => {
    await withTagDocument(async (web, native) => {
        await call(native, 'command', { type: 'splitBlock', at: AFTER_NODE });
        await exchangeUntilIdle([web, native]);

        await assertConverged([web, native]);
        const nativeDocument = await documentOf(native);
        assert.deepEqual(
            nativeDocument,
            canonicalDocumentShape(
                doc([
                    paragraph([text(TEXT_BEFORE_NODE), tag(TAG_ID, NODE_TEXT)]),
                    paragraph([text(TEXT_AFTER_NODE)]),
                ]),
            ),
            `the split did not leave the node intact in the first paragraph: ${JSON.stringify(nativeDocument)}`,
        );
    });
});
