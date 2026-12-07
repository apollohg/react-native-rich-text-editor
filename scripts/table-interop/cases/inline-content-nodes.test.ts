import assert from 'node:assert/strict';
import test from 'node:test';
import { assertConverged, canonicalDocumentShape } from '../assertions.js';
import {
    call,
    exchangeUntilIdle,
    inlineNodeFixture,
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
        inlineNodeFixture('tiptap'),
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

async function assertTiptapReadsIntegerTagId(web: Peer, id: number): Promise<void> {
    const [webTag] = tagNodesIn(await documentOf(web));
    const readId = webTag?.attrs?.[TAG_ID_ATTR];
    assert.ok(
        readId === id && Number.isInteger(readId),
        `the Tiptap peer read the tag attrs as ${JSON.stringify(webTag?.attrs)} instead of the integer id ${id}`,
    );
}

test('tiptap node reaches the native peer unchanged', async () => {
    await withTagDocument(async (web, native) => {
        assert.deepEqual(
            await documentOf(native),
            canonicalDocumentShape(TAG_DOC),
            `the native peer did not receive TAG_DOC: ${JSON.stringify(await documentOf(native))}`,
        );
        await assertConverged([web, native]);
        await assertTiptapReadsIntegerTagId(web, TAG_ID);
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
        await assertTiptapReadsIntegerTagId(web, UPDATED_TAG_ID);
        await assertConverged([web, native]);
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
        const nativeDocument = await documentOf(native);
        assert.deepEqual(
            nativeDocument,
            canonicalDocumentShape(
                doc([paragraph([text(`${TEXT_BEFORE_NODE}${TEXT_AFTER_NODE}`)])]),
            ),
            `the native delete did not remove the node edited concurrently: ${JSON.stringify(nativeDocument)}`,
        );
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
