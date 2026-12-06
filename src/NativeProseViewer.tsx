import type { AtomViewport } from './AtomHost';
import React, { useCallback, useEffect, useMemo } from 'react';
import { View, type NativeSyntheticEvent, type ViewProps } from 'react-native';

import {
    serializeEditorImageLoadingPolicy,
    type EditorImageLoadingPolicy,
} from './ImageLoadingPolicy';
import {
    resolveEditorResourceLimits,
    type EditorResourceLimits,
    type ResolvedEditorResourceLimits,
} from './ResourceLimits';
import { serializeEditorTheme, type EditorTheme } from './EditorTheme';
import type { DocumentJSON } from './NativeEditorBridge';
import { normalizeEditorAddons, withMentionsSchema } from './addons';
import type {
    EditorAddons,
    CodeHighlightingAddonOptions,
    MentionPressEvent,
    MentionsAddonOptions,
} from './EditorAddon';
import { withAtomsSchema, type AtomNodeDefinition } from './atoms';
import { useViewerAtoms, type RichTextViewerAtomAttrsUpdateEvent } from './useViewerAtoms';
import NativePreparedProseViewer from './specs/PreparedProseViewerNativeComponent';
import {
    serializePreparedProseViewerConfiguration,
    type PreparedProseViewerConfiguration,
} from './ViewerConfiguration';
import { defaultSchema, type SchemaDefinition } from './schemas';
import { warnUndeclaredNodeTypes } from './schemaNodeTypeWarning';
import { parseJsonObject } from './JsonObject';
import {
    INVALID_INLINE_NODE_ATTRIBUTES_ERROR_CODE,
    parseInlineNodeAttrsJson,
    type InlineNodePressEvent,
} from './inlineNodes';

const VIEWER_ERROR_DOMAIN = 'viewer';
const INVALID_MENTION_ATTRIBUTES_ERROR_CODE = 'INVALID_MENTION_ATTRIBUTES';
const INVALID_MENTION_ATTRIBUTES_MESSAGE = 'The prepared mention attributes are not a JSON object.';
const INVALID_INLINE_NODE_ATTRIBUTES_MESSAGE =
    'The prepared inline node attributes are not a JSON object.';

export type {
    RichTextViewerAtomAttrsUpdateEvent,
    NativeProseViewerAtomAttrsUpdateEvent,
} from './useViewerAtoms';

interface RichTextViewerLinkPressNativeEvent {
    href: string;
    text: string;
}

interface RichTextViewerMentionPressNativeEvent {
    docPos: number;
    label: string;
    attrsJson: string;
}

interface RichTextViewerInlineNodePressNativeEvent {
    nodeType: string;
    docPos: number;
    attrsJson: string;
    text: string;
}

/** A parse, layout, or rendering failure reported by the native viewer. */
export interface RichTextViewerErrorEvent {
    /** Native subsystem that raised the failure, e.g. `'viewer'`. */
    domain: string;
    /** Stable failure code, e.g. `'INVALID_MENTION_ATTRIBUTES'`. */
    code: string;
    message: string;
    /** Whether the viewer gave up on this content, as opposed to skipping one element. */
    fatal: boolean;
}

/** A tap on a mention node. Requires a mention addon with `onPress`. */
export type RichTextViewerMentionPressEvent = MentionPressEvent;

/** A tap on link-marked text. Requires `enableLinkTaps` and `onPressLink`. */
export interface RichTextViewerLinkPressEvent {
    /** The link mark's `href` attribute. */
    href: string;
    /** The text the link mark covers. */
    text: string;
}

/** Mention rendering and press handling for the viewer. */
export type RichTextViewerMentionsConfig = MentionsAddonOptions;

export type RichTextViewerAddons = EditorAddons;

/** Props shared by both content forms of {@link RichTextViewerProps}. */
export interface RichTextViewerBaseProps extends ViewProps {
    /** Schema the content is parsed against. Defaults to {@link defaultSchema}; the mention node is always added. */
    schema?: SchemaDefinition;
    /** React renderers for custom block atoms; their node specs are added to the schema. */
    atoms?: readonly AtomNodeDefinition<any>[];
    /** Whether persisted atom attributes are read-only. Defaults to true; prose is always read-only. */
    readOnly?: boolean;
    /** Whether atom controls receive input. Defaults to true, independently of readOnly. */
    atomsInteractive?: boolean;
    /** Opt-in atom virtualization; range is relative to the native viewer content. */
    atomViewport?: AtomViewport;
    /** Handles an atom update request. Persist it in the app and supply updated content. */
    onUpdateAtomAttrs?: (event: RichTextViewerAtomAttrsUpdateEvent) => void | Promise<void>;
    /** Native content theme. See {@link EditorTheme}. */
    theme?: EditorTheme;
    /** Whether `data:` image sources are admitted. Defaults to false. */
    allowBase64Images?: boolean;
    /** Bounds image fetching and decoding. See {@link EditorImageLoadingPolicy}. */
    imageLoadingPolicy?: EditorImageLoadingPolicy;
    /** Bounds the content the viewer will parse. See {@link EditorResourceLimits}. */
    resourceLimits?: EditorResourceLimits;
    /** Whether content with no text measures to zero height. Defaults to true. */
    collapseTrailingEmptyParagraphs?: boolean;
    /** Whether link-marked text is tappable. Defaults to true. */
    enableLinkTaps?: boolean;
    /** Whether image nodes are fetched and drawn. Defaults to true. */
    renderImages?: boolean;
    /**
     * Bump this to discard the prepared layout after the app's font
     * environment changes (a newly registered font, a font-scale change).
     * Defaults to 0.
     */
    fontEnvironmentRevision?: number;
    addons?: RichTextViewerAddons;
    /** Called when link-marked text is tapped. */
    onPressLink?: (event: RichTextViewerLinkPressEvent) => void;
    /** Called when an inline content node is tapped. Setting it enables inline node taps. */
    onPressInlineNode?: (event: InlineNodePressEvent) => void;
    /** Called when the viewer cannot parse, lay out, or render the content. */
    onError?: (error: RichTextViewerErrorEvent) => void;
}

interface RichTextViewerJsonProps extends RichTextViewerBaseProps {
    /** ProseMirror JSON document, or a JSON string holding one. */
    contentJSON: DocumentJSON | string;
    contentHTML?: never;
}

interface RichTextViewerHtmlProps extends RichTextViewerBaseProps {
    /** HTML document. Sanitize untrusted HTML before passing it here. */
    contentHTML: string;
    contentJSON?: never;
}

/**
 * Props for {@link RichTextViewer}. Supply exactly one content source:
 * `contentJSON` or `contentHTML`.
 */
export type RichTextViewerProps = RichTextViewerJsonProps | RichTextViewerHtmlProps;

const serializedJsonCache = new WeakMap<object, string>();

function stringifyCachedJson(value: DocumentJSON): string {
    const cached = serializedJsonCache.get(value);

    if (cached != null) {
        return cached;
    }

    const serialized = JSON.stringify(value);
    serializedJsonCache.set(value, serialized);

    return serialized;
}

function resolveViewerConfiguration(
    schema: SchemaDefinition,
    allowBase64Images: boolean,
    resourceLimits: ResolvedEditorResourceLimits | undefined,
    mentions: RichTextViewerMentionsConfig | undefined,
    codeHighlighting: CodeHighlightingAddonOptions | undefined
): PreparedProseViewerConfiguration {
    return {
        initialization: { type: 'localEmpty' },
        ...(codeHighlighting ? { codeHighlighting } : {}),
        schema,
        ...(allowBase64Images ? { policy: { allowBase64Images: true } } : {}),
        ...(resourceLimits ? { limits: { resource: resourceLimits } } : {}),
        ...(mentions?.trigger || mentions?.prefix
            ? {
                mentions: {
                    ...(mentions.trigger ? { trigger: mentions.trigger } : {}),
                    ...(mentions.prefix ? { prefix: mentions.prefix } : {}),
                },
            }
            : {}),
    };
}

/**
 * Read-only renderer for HTML or ProseMirror JSON. It prepares a native
 * layout and measures to that layout's exact size, so the host must give it a
 * finite width; no editor session is created and no document handle is
 * needed.
 *
 * Requires the New Architecture.
 *
 * @example
 * ```tsx
 * <RichTextViewer
 *     contentHTML='<p>Read-only content</p>'
 *     theme={{ text: { fontSize: 16 } }}
 *     onPressLink={({ href }) => openLink(href)}
 * />
 * ```
 */
export function RichTextViewer(props: RichTextViewerProps) {
    const {
        contentJSON,
        contentHTML,
        schema,
        atoms,
        readOnly = true,
        atomsInteractive = true,
        atomViewport,
        onUpdateAtomAttrs,
        theme,
        allowBase64Images = false,
        imageLoadingPolicy,
        resourceLimits,
        collapseTrailingEmptyParagraphs = true,
        enableLinkTaps = true,
        renderImages = true,
        fontEnvironmentRevision = 0,
        addons,
        onPressLink,
        onPressInlineNode,
        onError,
        ...viewProps
    } = props;

    const { mentions, codeHighlighting } = useMemo(() => normalizeEditorAddons(addons), [ addons ]);

    const resolvedResourceLimits = useMemo(
        () => (resourceLimits ? resolveEditorResourceLimits(resourceLimits) : undefined),
        [ resourceLimits ]
    );

    const viewerSchema = useMemo(
        () => withAtomsSchema(withMentionsSchema(schema ?? defaultSchema), atoms ?? []),
        [ schema, atoms ]
    );

    const configJson = useMemo(
        () =>
            serializePreparedProseViewerConfiguration(
                resolveViewerConfiguration(
                    viewerSchema,
                    allowBase64Images,
                    resolvedResourceLimits,
                    mentions,
                    codeHighlighting
                )
            ),
        [ allowBase64Images,
            mentions,
            resolvedResourceLimits,
            viewerSchema,
            codeHighlighting ]
    );

    useEffect(() => {
        if (!__DEV__ || contentJSON === undefined) {
            return;
        }

        warnUndeclaredNodeTypes('RichTextViewer', contentJSON, viewerSchema);
    }, [ contentJSON, viewerSchema ]);

    const themeJson = useMemo(
        () => serializeEditorTheme(theme, mentions?.theme),
        [ mentions?.theme, theme ]
    );

    const imagePolicyJson = useMemo(
        () => serializeEditorImageLoadingPolicy(imageLoadingPolicy),
        [ imageLoadingPolicy ]
    );

    const sourceKind = contentJSON === undefined ? 'html' : 'json';

    const source = useMemo(() => {
        if (contentJSON === undefined) {
            return contentHTML ?? '';
        }

        return typeof contentJSON === 'string' ? contentJSON : stringifyCachedJson(contentJSON);
    }, [ contentHTML, contentJSON ]);

    const atomIdentity = useMemo(
        () => ({
            sourceKind, source, configJson, themeJson, imagePolicyJson, renderImages, collapseTrailingEmptyParagraphs, fontEnvironmentRevision,
        }),
        [
            sourceKind,
            source,
            configJson,
            themeJson,
            imagePolicyJson,
            renderImages,
            collapseTrailingEmptyParagraphs,
            fontEnvironmentRevision,
        ]
    );

    const viewerAtoms = useViewerAtoms({
        atoms,
        identity: atomIdentity,
        themeJson,
        readOnly,
        interactive: atomsInteractive,
        viewport: atomViewport,
        onUpdateAtomAttrs,
        onError,
    });

    const handlePressLink = useCallback(
        (event: NativeSyntheticEvent<RichTextViewerLinkPressNativeEvent>) => {
            onPressLink?.(event.nativeEvent);
        },
        [ onPressLink ]
    );

    const handlePressMention = useCallback(
        (event: NativeSyntheticEvent<RichTextViewerMentionPressNativeEvent>) => {
            const { docPos, label, attrsJson } = event.nativeEvent;
            const attrs = parseJsonObject(attrsJson);

            if (attrs === null) {
                onError?.({
                    domain: VIEWER_ERROR_DOMAIN,
                    code: INVALID_MENTION_ATTRIBUTES_ERROR_CODE,
                    message: INVALID_MENTION_ATTRIBUTES_MESSAGE,
                    fatal: false,
                });

                return;
            }

            mentions?.onPress?.({ docPos, label, attrs });
        },
        [ mentions, onError ]
    );

    const handlePressInlineNode = useCallback(
        (event: NativeSyntheticEvent<RichTextViewerInlineNodePressNativeEvent>) => {
            const { nodeType, docPos, attrsJson, text } = event.nativeEvent;
            const attrs = parseInlineNodeAttrsJson(attrsJson);

            if (attrs === null) {
                onError?.({
                    domain: VIEWER_ERROR_DOMAIN,
                    code: INVALID_INLINE_NODE_ATTRIBUTES_ERROR_CODE,
                    message: INVALID_INLINE_NODE_ATTRIBUTES_MESSAGE,
                    fatal: false,
                });

                return;
            }

            onPressInlineNode?.({ nodeType, docPos, attrs, text });
        },
        [ onPressInlineNode, onError ]
    );

    const handleError = useCallback(
        (event: NativeSyntheticEvent<RichTextViewerErrorEvent>) => {
            onError?.(event.nativeEvent);
        },
        [ onError ]
    );

    const nativeViewer = (
        <NativePreparedProseViewer
            {...(viewerAtoms.enabled ? { style: { alignSelf: 'stretch' as const } } : viewProps)}
            sourceKind={sourceKind}
            source={source}
            configJson={configJson}
            themeJson={viewerAtoms.themeJson}
            onAtomLayout={viewerAtoms.enabled ? viewerAtoms.onAtomLayout : undefined}
            imagePolicyJson={imagePolicyJson}
            imagesEnabled={renderImages}
            collapsesWhenEmpty={collapseTrailingEmptyParagraphs}
            enableLinkTaps={enableLinkTaps && onPressLink != null}
            mentionInteractionsEnabled={mentions?.onPress != null}
            inlineNodeInteractionsEnabled={onPressInlineNode != null}
            fontEnvironmentRevision={fontEnvironmentRevision}
            onPressLink={onPressLink ? handlePressLink : undefined}
            onPressMention={mentions?.onPress ? handlePressMention : undefined}
            onPressInlineNode={onPressInlineNode ? handlePressInlineNode : undefined}
            onError={onError ? handleError : undefined}
        />
    );

    if (!viewerAtoms.enabled) {
        return nativeViewer;
    }

    return (
        <View {...viewProps}>
            <View style={{ alignSelf: 'stretch' }} onLayout={viewerAtoms.onContainerLayout}>
                {nativeViewer}
                {viewerAtoms.children}
            </View>
        </View>
    );
}

/** @deprecated Use RichTextViewerErrorEvent instead. */
export type NativeProseViewerErrorEvent = RichTextViewerErrorEvent;

/** @deprecated Use RichTextViewerMentionPressEvent instead. */
export type NativeProseViewerMentionPressEvent = RichTextViewerMentionPressEvent;

/** @deprecated Use RichTextViewerLinkPressEvent instead. */
export type NativeProseViewerLinkPressEvent = RichTextViewerLinkPressEvent;

/** @deprecated Use RichTextViewerMentionsConfig instead. */
export type NativeProseViewerMentionsConfig = RichTextViewerMentionsConfig;

/** @deprecated Use RichTextViewerAddons instead. */
export type NativeProseViewerAddons = RichTextViewerAddons;

/** @deprecated Use RichTextViewerBaseProps instead. */
export type NativeProseViewerBaseProps = RichTextViewerBaseProps;

/** @deprecated Use RichTextViewerProps instead. */
export type NativeProseViewerProps = RichTextViewerProps;

/** @deprecated Use RichTextViewer instead. */
export const NativeProseViewer = RichTextViewer;
