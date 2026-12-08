package com.apollohg.editor.viewer

import android.content.Context
import android.graphics.Rect
import android.view.View
import com.apollohg.editor.INLINE_NODE_PRESS_ATTRS_JSON
import com.apollohg.editor.INLINE_NODE_PRESS_DOC_POS
import com.apollohg.editor.INLINE_NODE_PRESS_NODE_TYPE
import com.apollohg.editor.INLINE_NODE_PRESS_TEXT
import com.apollohg.editor.ImageLoadingPolicy
import com.apollohg.editor.ProseViewerConfiguration
import com.apollohg.editor.ProseViewerError
import com.apollohg.editor.ProseViewerSource
import com.facebook.react.bridge.Arguments
import com.facebook.react.bridge.ReadableMap
import com.facebook.react.bridge.WritableMap
import com.facebook.react.module.annotations.ReactModule
import com.facebook.react.uimanager.ReactStylesDiffMap
import com.facebook.react.uimanager.SimpleViewManager
import com.facebook.react.uimanager.StateWrapper
import com.facebook.react.uimanager.ThemedReactContext
import com.facebook.react.uimanager.UIManagerHelper
import com.facebook.react.uimanager.ViewManagerDelegate
import com.facebook.react.uimanager.events.Event
import com.facebook.react.viewmanagers.PreparedProseViewerManagerDelegate
import com.facebook.react.viewmanagers.PreparedProseViewerManagerInterface
import com.facebook.yoga.YogaMeasureMode
import com.facebook.yoga.YogaMeasureOutput
import java.util.WeakHashMap
import java.util.concurrent.atomic.AtomicLong
import kotlin.math.roundToInt
import org.json.JSONArray
import org.json.JSONObject

internal fun fabricConstraintPixels(value: Float): Int? {
    if (!value.isFinite() || value <= 0f || value > Int.MAX_VALUE.toFloat()) return null
    return value.roundToInt().takeIf { it > 0 }
}

internal fun fabricPixelsToDp(value: Float, density: Float): Float? {
    if (!value.isFinite() || value < 0f || !density.isFinite() || density <= 0f) return null
    return value / density
}

internal data class ViewerAtomLayoutEvent(
    val generation: String,
    val revision: String,
    val layoutWidth: Double,
    val atomsJson: String
)

internal data class ViewerInlineNodePressEvent(
    val nodeType: String,
    val docPos: Double,
    val attrsJson: String,
    val text: String
)

/** Fabric ViewManager; Yoga measurement creates the artifact and mounting only acquires it. */
@ReactModule(name = PreparedProseViewerManager.REACT_CLASS)
internal class PreparedProseViewerManager(
    private val imagePipelineFactory: () -> ViewerImagePipeline = { ViewerImagePipeline() }
) : SimpleViewManager<PreparedProseDrawingView>(),
    PreparedProseViewerManagerInterface<PreparedProseDrawingView> {
    private val delegate: ViewManagerDelegate<PreparedProseDrawingView> =
        PreparedProseViewerManagerDelegate(this)
    private val states = WeakHashMap<PreparedProseDrawingView, ViewState>()
    internal var atomLayoutEventSinkForTesting: ((ViewerAtomLayoutEvent) -> Unit)? = null
    internal var inlineNodePressEventSinkForTesting: ((ViewerInlineNodePressEvent) -> Unit)? = null

    override fun getName(): String = REACT_CLASS

    override fun getDelegate(): ViewManagerDelegate<PreparedProseDrawingView> = delegate

    override fun createViewInstance(context: ThemedReactContext): PreparedProseDrawingView =
        PreparedProseDrawingView(context).also { view ->
            view.preparesTableCellsBeforeDrawing = true
            val state = ViewState(
                imagePipeline = imagePipelineFactory(),
                viewportHeight = { context.resources.displayMetrics.heightPixels }
            )
            states[view] = state
            state.tableMeasurements = ProgressiveTableMeasurementController(
                deliver = { completion -> view.post { if (view.isAttachedToWindow) completion() } },
                publish = { artifact -> publishTableGeometry(view, state, artifact) }
            )
            view.onPrepareTableGeometry = { viewport ->
                val artifact = view.preparedLayout
                val current = state.requestOrNull()
                if (state.pendingTableGeneration != null) {
                    true
                } else if (artifact == null ||
                    artifact.key.generationIdentity != current?.generationIdentity
                ) {
                    false
                } else if (state.tableMeasurements?.hasPendingMeasurements == true &&
                    progressiveTableViewportHeight(view) == 0
                ) {
                    requestEagerTableGeometry(view, state)
                    true
                } else if (state.pendingTableReveal != null) {
                    val (identity, index) = requireNotNull(state.pendingTableReveal)
                    state.tableAnchor = null
                    state.pendingTableReveal = null
                    val surface = com.apollohg.editor.tables.ViewerTablePresentation.surfaces(
                        artifact
                    )
                        .firstOrNull { it.identity == identity }
                    surface?.let {
                        view.tableAccessibilityLocation(it, index)?.cell
                    }?.let(view::revealTableAccessibilityCell)
                    true
                } else {
                    state.tableAnchor?.restore(artifact)
                    state.tableAnchor = null
                    val changed = state.tableMeasurements?.prepareViewport(viewport) == true
                    if (!changed) {
                        view.post {
                            if (view.isAttachedToWindow && state.pendingTableGeneration == null &&
                                view.preparedLayout?.key?.generationIdentity ==
                                state.requestOrNull()?.generationIdentity
                            ) {
                                state.tableMeasurements?.start()
                            }
                        }
                    }
                    changed
                }
            }
            view.onPrepareTableCellGeometry = { identity, index ->
                val currentGeometry =
                    view.preparedLayout?.key?.generationIdentity ==
                        state.requestOrNull()?.generationIdentity
                if (currentGeometry && state.pendingTableGeneration == null) {
                    state.tableMeasurements?.prepareCell(
                        identity,
                        index,
                        progressiveTableViewportHeight(view)
                    )
                }
                if (!currentGeometry || state.pendingTableGeneration != null) {
                    state.pendingTableReveal = identity to index
                    false
                } else {
                    state.tableAnchor = null
                    true
                }
            }
            view.addOnAttachStateChangeListener(object : View.OnAttachStateChangeListener {
                override fun onViewAttachedToWindow(attached: View) {
                    installCachedLayout(view)
                }
                override fun onViewDetachedFromWindow(detached: View) {
                    state.tableMeasurements?.cancel()
                    state.tableAnchor = null
                    state.pendingTableReveal = null
                }
            })
            view.onCodeHighlightsReady = { state.publishFontRevision(1) }
            view.onUsableMetricsChanged = { installCachedLayout(view) }
            view.onVisibleRectChanged = { dispatchAtomLayout(view, state) }
            view.onTableGeometryChanged = { dispatchAtomLayout(view, state) }
            view.onVisibleImagesChanged =
                { visible, attachments -> state.requestVisibleImages(visible, attachments) }
            view.onFontConfigurationChanged =
                { configuration -> state.fontEnvironment.onConfigurationChanged(configuration) }
            view.onInteractionActivated = { interaction -> dispatchInteraction(view, interaction) }
            state.fontEnvironment.onInvalidated =
                { revision -> state.publishFontRevision(revision) }
            state.fontEnvironment.activate(deliverPending = true)
            state.imagePipeline.onPixels = { attachment, lease ->
                val request = state.requestOrNull()
                if (request != null &&
                    state.imagePipeline.acceptsCompletion(request.semanticGenerationIdentity)
                ) {
                    view.putImageLease(attachment.id, lease)
                } else {
                    lease.close()
                }
            }
            state.imagePipeline.onPixelsReleased = view::removeImageLeases
            state.imagePipeline.onIntrinsicMetadata = { attachment, width, height ->
                if (state.recordIntrinsicSize(attachment, width, height)) {
                    state.publishAttachmentRevision()
                }
            }
            state.imagePipeline.onResourceFailure =
                { attachment -> dispatchResourceError(view, attachment) }
        }

    override fun onDropViewInstance(view: PreparedProseDrawingView) {
        states.remove(view)?.let { state ->
            state.finishWithoutMountedReplacement(view)
            state.release()
        }
        view.onPrepareTableGeometry = null
        view.onPrepareTableCellGeometry = null
        view.onCodeHighlightsReady = null
        view.onUsableMetricsChanged = null
        view.onVisibleRectChanged = null
        view.onTableGeometryChanged = null
        view.onVisibleImagesChanged = null
        view.onFontConfigurationChanged = null
        view.onInteractionActivated = null
        view.clearImageLeases()
        view.install(null)
        super.onDropViewInstance(view)
    }

    override fun onSurfaceStopped(surfaceId: Int) {
        // Yoga can measure a component that never receives a mounted View, so
        // the weak view map is only supplemental lifecycle bookkeeping. The
        // registry cleanup is intentionally unconditional and surface-wide.
        PreparedProseLayoutRegistry.shared.deactivateFabricSurfaceId(surfaceId)
        states.entries.forEach { (view, state) ->
            if (state.ownsFabricSurface(surfaceId)) {
                state.release()
                view.clearImageLeases()
                view.install(null)
            }
        }
        super.onSurfaceStopped(surfaceId)
    }

    /** Test-only Fabric-side per-surface accounting; cache bytes stay separate. */
    internal fun retainedSurfaceBytesForTesting(view: PreparedProseDrawingView): Long =
        states[view]?.retainedSurfaceBytesForTesting(view)
            ?: PreparedProseDrawingView.retainedImagePixelsBytes(emptyMap<String, Any>())

    override fun updateState(
        view: PreparedProseDrawingView,
        props: ReactStylesDiffMap,
        stateWrapper: StateWrapper
    ): Any? {
        val state = states.getOrPut(view, ::ViewState)
        state.fontEnvironment.activate(deliverPending = true)
        state.replaceStateWrapper(stateWrapper, stateWrapper.stateData?.fabricRevisionsOrNull())
        state.beginSemanticImageGeneration(view)
        reconcile(view, state)
        return null
    }

    override fun setSourceKind(view: PreparedProseDrawingView, value: String?) =
        update(view) { sourceKind = value ?: "json" }

    override fun setSource(view: PreparedProseDrawingView, value: String?) =
        update(view) { source = value.orEmpty() }

    override fun setConfigJson(view: PreparedProseDrawingView, value: String?) =
        update(view) { configJson = value ?: "{}" }

    override fun setThemeJson(view: PreparedProseDrawingView, value: String?) =
        update(view) { themeJson = value }

    override fun setImagePolicyJson(view: PreparedProseDrawingView, value: String?) =
        update(view) { imagePolicyJson = value }

    override fun setImagesEnabled(view: PreparedProseDrawingView, value: Boolean) =
        update(view) { imagesEnabled = value }

    override fun setCollapsesWhenEmpty(view: PreparedProseDrawingView, value: Boolean) =
        update(view) { collapsesWhenEmpty = value }

    override fun setEnableLinkTaps(view: PreparedProseDrawingView, value: Boolean) {
        // Capability only filters the installed interaction/accessibility
        // nodes. It must not reconcile, acquire, or replace the generation.
        view.linkInteractionsEnabled = value
    }

    override fun setMentionInteractionsEnabled(view: PreparedProseDrawingView, value: Boolean) {
        view.mentionInteractionsEnabled = value
    }

    override fun setInlineNodeInteractionsEnabled(view: PreparedProseDrawingView, value: Boolean) {
        view.inlineNodeInteractionsEnabled = value
    }

    override fun setFontEnvironmentRevision(view: PreparedProseDrawingView, value: Int) =
        update(view) { fontEnvironmentRevision = value.coerceAtLeast(0).toLong() }

    override fun onAfterUpdateTransaction(view: PreparedProseDrawingView) {
        super.onAfterUpdateTransaction(view)
        val state = states[view] ?: return
        state.beginSemanticImageGeneration(view)
        reconcile(view, state)
    }

    override fun measure(
        context: Context,
        localData: ReadableMap?,
        props: ReadableMap?,
        state: ReadableMap?,
        width: Float,
        widthMode: YogaMeasureMode,
        height: Float,
        heightMode: YogaMeasureMode,
        attachmentsPositions: FloatArray?
    ): Long {
        val density = context.resources.displayMetrics.density
        val fontScale = context.resources.configuration.fontScale
        val surface = localData?.let(::surfaceToken)
        val finalLayout = FabricLeaseHandleBridge.currentFinalLayout()
        val leaseHandle = FabricLeaseHandleBridge.currentHandle()
        // A state snapshot can outlive its C++ family. Only the synchronous
        // native thread-local handle proves this Yoga callback still belongs
        // to an active exact state incarnation.
        if (surface != null && leaseHandle <= 0L) {
            PreparedProseInstrumentation.trace("measure") {
                "declined: $surface has no live native lease handle"
            }
            return YogaMeasureOutput.make(0f, 0f)
        }
        val request =
            requestFrom(props, state, leaseHandle, context.resources.displayMetrics.heightPixels)
        if (request == null) {
            // An incomplete/stale Yoga callback has not named an exact
            // generation. It must never tear down a newer incarnation on the
            // same surface; recycle and surface-stop own terminal cleanup.
            PreparedProseInstrumentation.trace("measure") {
                "declined: state named no exact generation (surface=$surface, handle=$leaseHandle)"
            }
            return YogaMeasureOutput.make(0f, 0f)
        }
        val widthPx = fabricConstraintPixels(width)
        // The registry begins and scopes this exact surface/component sidecar
        // around preparation, so an LRU miss cannot borrow another surface.
        val artifact = try {
            if (finalLayout != null && surface != null && widthPx != null) {
                PreparedProseLayoutRegistry.shared.prepareFinalLayout(
                    request,
                    widthPx,
                    density,
                    finalLayout.contentOriginXPx,
                    finalLayout.contentOriginYPx,
                    surface,
                    leaseHandle,
                    fontScale
                )
            } else if (
                (widthMode != YogaMeasureMode.EXACTLY && widthMode != YogaMeasureMode.AT_MOST) ||
                widthPx == null
            ) {
                PreparedProseLayoutRegistry.shared.measure(
                    request,
                    0,
                    density,
                    fabricSurface = surface,
                    fabricLeaseHandle = leaseHandle,
                    fontScale = fontScale
                )
            } else {
                PreparedProseLayoutRegistry.shared.measure(
                    request,
                    widthPx,
                    density,
                    fabricSurface = surface,
                    fabricLeaseHandle = leaseHandle,
                    fontScale = fontScale
                )
            }
        } catch (required: TableGeometryRevisionRequired) {
            return measuredSize(required.widthPx, required.heightPx, density, height, heightMode)
        }
        return measuredSize(artifact.widthPx, artifact.heightPx, density, height, heightMode)
    }

    private fun measuredSize(
        widthPx: Int,
        heightPx: Int,
        density: Float,
        height: Float,
        heightMode: YogaMeasureMode
    ): Long {
        val measuredWidth = fabricPixelsToDp(widthPx.toFloat(), density) ?: 0f
        val intrinsicHeight = fabricPixelsToDp(heightPx.toFloat(), density) ?: 0f
        val constrainedHeight = fabricPixelsToDp(height, density)
        val measuredHeight = when (heightMode) {
            YogaMeasureMode.EXACTLY -> constrainedHeight ?: 0f

            YogaMeasureMode.AT_MOST -> constrainedHeight?.let { minOf(intrinsicHeight, it) }
                ?: intrinsicHeight

            else -> intrinsicHeight
        }
        return YogaMeasureOutput.make(measuredWidth, measuredHeight)
    }

    private fun update(view: PreparedProseDrawingView, mutation: ViewState.() -> Unit) {
        val state = states.getOrPut(view, ::ViewState)
        state.mutation()
    }

    private fun installCachedLayout(view: PreparedProseDrawingView) {
        val state = states[view] ?: run {
            PreparedProseInstrumentation.trace("mount") {
                "declined: no view state (tag=${view.id})"
            }
            return
        }
        val request = state.requestOrNull() ?: run {
            PreparedProseInstrumentation.trace("mount") {
                "declined: props/state have not yet named a request (tag=${view.id})"
            }
            return
        }
        val surfaceId = UIManagerHelper.getSurfaceId(view)
        if (surfaceId < 0 || view.id <= 0) {
            PreparedProseInstrumentation.trace("mount") {
                "declined: surfaceId=$surfaceId tag=${view.id}"
            }
            state.finishWithoutMountedReplacement(view)
            return
        }
        val surface = FabricSurfaceToken(surfaceId, view.id)
        val generation = state.adopt(surface, request)
        state.bindFabricAttachmentState(generation)
        val ticket = PreparedProseLayoutRegistry.shared.acquirePreparedMountTicket(
            generation,
            request.nativeFontRevision
        )
        if (ticket == null) {
            PreparedProseInstrumentation.trace("mount") {
                "miss: no final layout ticket for $generation"
            }
            prepareCurrentTicket(view, state)
            return
        }
        installPreparedTicket(view, state, ticket)
    }

    private fun installPreparedTicket(
        view: PreparedProseDrawingView,
        state: ViewState,
        ticket: PreparedMountTicket
    ) {
        val currentRequest = state.requestOrNull() ?: return
        if (ticket.nativeFontRevision != currentRequest.nativeFontRevision) {
            prepareCurrentTicket(view, state)
            return
        }
        PreparedProseInstrumentation.trace("mount") {
            "installed: ${ticket.generation} widthPx=${ticket.contentWidthPx} heightPx=${ticket.artifact.heightPx}"
        }
        if (ticket.generation.generationIdentity != currentRequest.generationIdentity) return
        state.installMountedReplacement(view, ticket)
        state.tableMeasurements?.install(ticket.artifact)
        state.pendingTableGeneration = null
        state.beginImages(view, ticket.artifact, currentRequest)
        state.installAtomArtifact(ticket.generation, ticket.artifact)
        dispatchAtomLayout(view, state, ticket)
        ticket.artifact.error?.let { dispatchError(view, currentRequest, it) }
    }

    private fun dispatchAtomLayout(
        view: PreparedProseDrawingView,
        state: ViewState,
        ticket: PreparedMountTicket? = null
    ) {
        val generation = state.generation ?: return
        val artifact = view.preparedLayout ?: return
        if (ticket != null &&
            (ticket.generation != generation || ticket.artifact !== artifact)
        ) {
            return
        }
        if (!state.ownsAtomArtifact(generation, artifact)) return
        val atoms =
            ViewerAtomConfiguration.parse(state.requestOrNull()?.configuration?.themeJson) ?: return
        val density = view.resources.displayMetrics.density
        if (!density.isFinite() || density <= 0f) return
        val rawAtoms = view.atomLayoutsJson(density)
        val projection =
            "${atoms.generation}\u0000${atoms.revision}\u0000${artifact.widthPx}\u0000$rawAtoms"
        if (!state.atomProjectionChanged(projection)) return
        val sequence = nextAtomPresentationSequence() ?: return
        val envelope = JSONObject().apply {
            put("format", "viewer-atoms-v2")
            put("presentationSequence", sequence)
            put("atoms", JSONArray(rawAtoms))
        }.toString()
        val event = ViewerAtomLayoutEvent(
            atoms.generation,
            atoms.revision,
            artifact.widthPx.toDouble() / density,
            envelope
        )
        atomLayoutEventSinkForTesting?.invoke(event) ?: dispatchViewerEvent(
            view,
            "topAtomLayout",
            Arguments.createMap().apply {
                putString("generation", atoms.generation)
                putString("revision", atoms.revision)
                putDouble("layoutWidth", artifact.widthPx.toDouble() / density)
                putString("atomsJson", envelope)
            }
        )
        state.recordAtomProjection(projection)
    }

    private fun publishTableGeometry(
        view: PreparedProseDrawingView,
        state: ViewState,
        artifact: PreparedProseLayout
    ) {
        val generation = state.generation ?: return
        val current = state.requestOrNull() ?: return
        if (!view.isAttachedToWindow ||
            current.generationIdentity != artifact.key.generationIdentity ||
            generation.generationIdentity != current.generationIdentity ||
            state.pendingTableGeneration != null
        ) {
            return
        }
        val revision = if (artifact.key.tableGeometryRevision == current.tableGeometryRevision) {
            nextTableGeometryRevision()
        } else {
            artifact.key.tableGeometryRevision
        }
        val next = current.copy(
            tableGeometryRevision = revision,
            tableGeometryPolicy = TableGeometryPolicy.STAGED
        )
        val prepared = PreparedProseLayoutRegistry.shared.stageTableGeometry(
            generation,
            next,
            artifact.copy(key = artifact.key.copy(tableGeometryRevision = revision))
        ) {
            state.generation == generation &&
                state.requestOrNull()?.generationIdentity == current.generationIdentity
        } ?: return
        state.tableAnchor =
            view.preparedLayout?.let { ProgressiveTableScrollAnchor.capture(view, it) }
        state.pendingTableGeneration = prepared.key.generationIdentity
        state.publishTableGeometryRevision(revision, TableGeometryPolicy.STAGED)
    }

    private fun requestEagerTableGeometry(view: PreparedProseDrawingView, state: ViewState) {
        val current = state.requestOrNull() ?: return
        if (current.tableGeometryPolicy == TableGeometryPolicy.EAGER) return
        state.tableAnchor =
            state.tableAnchor
                ?: view.preparedLayout?.let { ProgressiveTableScrollAnchor.capture(view, it) }
        val revision = nextTableGeometryRevision()
        state.pendingTableGeneration = current.copy(
            tableGeometryRevision = revision,
            tableGeometryPolicy = TableGeometryPolicy.EAGER,
            tableMeasurementViewportHeightPx = 0
        ).generationIdentity
        state.publishTableGeometryRevision(revision, TableGeometryPolicy.EAGER)
    }

    private fun prepareCurrentTicket(view: PreparedProseDrawingView, state: ViewState) {
        val generation = state.generation ?: return
        if (PreparedProseLayoutRegistry.shared.requiresTableGeometryRevision(generation)) {
            requestEagerTableGeometry(view, state)
            return
        }
        val started = PreparedProseLayoutRegistry.shared.prepareForFabricMount(
            generation
        ) { prepared ->
            view.post {
                val current = states[view] ?: return@post
                if (current.generation != generation) return@post
                if (PreparedProseLayoutRegistry.shared.requiresTableGeometryRevision(generation)) {
                    requestEagerTableGeometry(view, current)
                    return@post
                }
                if (!prepared) {
                    if (current.requestOrNull()?.tableGeometryPolicy ==
                        TableGeometryPolicy.STAGED
                    ) {
                        requestEagerTableGeometry(view, current)
                    }
                    return@post
                }
                val request = current.requestOrNull() ?: return@post
                val ticket = PreparedProseLayoutRegistry.shared.acquirePreparedMountTicket(
                    generation,
                    request.nativeFontRevision
                )
                if (ticket != null) {
                    installPreparedTicket(view, current, ticket)
                } else if (PreparedProseLayoutRegistry.shared.requiresTableGeometryRevision(
                        generation
                    )
                ) {
                    requestEagerTableGeometry(view, current)
                }
            }
        }
        if (!started && state.requestOrNull()?.tableGeometryPolicy == TableGeometryPolicy.STAGED) {
            requestEagerTableGeometry(view, state)
        }
    }

    private fun dispatchError(
        view: PreparedProseDrawingView,
        request: ProseViewerRequest,
        error: ProseViewerError
    ) {
        val state = states[view] ?: return
        if (!state.errorReporter.shouldReport(request.semanticGenerationIdentity)) return
        dispatchViewerEvent(
            view,
            EVENT_ERROR,
            Arguments.createMap().apply {
                putString("domain", error.domain)
                putString("code", error.code.value)
                putString("message", error.message)
                putBoolean("fatal", true)
            }
        )
    }

    private fun dispatchResourceError(
        view: PreparedProseDrawingView,
        attachment: ViewerImageAttachment
    ) {
        val state = states[view] ?: return
        state.requestOrNull() ?: return
        if (!state.recordResourceFailure(attachment.ordinal)) return
        dispatchViewerEvent(
            view,
            EVENT_ERROR,
            Arguments.createMap().apply {
                putString("domain", "viewer.resource")
                putString("code", "RESOURCE_LOAD_FAILED")
                putString("message", "An image resource could not be loaded.")
                putBoolean("fatal", false)
            }
        )
    }

    private fun dispatchInteraction(
        view: PreparedProseDrawingView,
        interaction: PreparedProseInteraction
    ): Boolean {
        when (interaction.kind) {
            PreparedProseInteraction.Kind.LINK -> dispatchViewerEvent(
                view,
                EVENT_PRESS_LINK,
                Arguments.createMap().apply {
                    putString("href", interaction.href)
                    putString("text", interaction.visibleText)
                }
            )

            PreparedProseInteraction.Kind.MENTION -> {
                val docPos = interaction.docPos ?: return false
                val attrsJson = interaction.attrsJson ?: return false
                dispatchViewerEvent(
                    view,
                    EVENT_PRESS_MENTION,
                    Arguments.createMap().apply {
                        putDouble("docPos", docPos.toDouble())
                        putString("label", interaction.label)
                        putString("attrsJson", attrsJson)
                    }
                )
            }

            PreparedProseInteraction.Kind.INLINE_NODE -> {
                val event = ViewerInlineNodePressEvent(
                    interaction.nodeType ?: return false,
                    (interaction.docPos ?: return false).toDouble(),
                    interaction.attrsJson ?: return false,
                    interaction.label
                )
                inlineNodePressEventSinkForTesting?.invoke(event) ?: dispatchViewerEvent(
                    view,
                    EVENT_PRESS_INLINE_NODE,
                    Arguments.createMap().apply {
                        putString(INLINE_NODE_PRESS_NODE_TYPE, event.nodeType)
                        putDouble(INLINE_NODE_PRESS_DOC_POS, event.docPos)
                        putString(INLINE_NODE_PRESS_ATTRS_JSON, event.attrsJson)
                        putString(INLINE_NODE_PRESS_TEXT, event.text)
                    }
                )
            }
        }
        return true
    }

    private fun dispatchViewerEvent(
        view: PreparedProseDrawingView,
        eventName: String,
        payload: WritableMap
    ) {
        val context = UIManagerHelper.getReactContext(view)
        // The one-argument replacement is unavailable on RN 0.76.
        @Suppress("DEPRECATION")
        UIManagerHelper.getEventDispatcherForReactTag(context, view.id)?.dispatchEvent(
            PreparedProseViewerEvent(
                UIManagerHelper.getSurfaceId(view),
                view.id,
                eventName,
                payload
            )
        )
    }

    private fun requestFrom(
        props: ReadableMap?,
        state: ReadableMap?,
        nativeLeaseHandle: Long = 0,
        viewportHeight: Int = 0
    ): ProseViewerRequest? {
        val revisions = state?.fabricRevisionsOrNull(nativeLeaseHandle) ?: return null
        return requestFrom(props, revisions, viewportHeight)
    }

    private fun requestFrom(
        props: ReadableMap?,
        revisions: FabricStateRevisions,
        viewportHeight: Int
    ): ProseViewerRequest {
        val sourceKind = props?.stringOrNull("sourceKind") ?: "json"
        val source = if (sourceKind == "html") {
            ProseViewerSource.Html(props?.stringOrNull("source").orEmpty())
        } else {
            ProseViewerSource.Json(props?.stringOrNull("source").orEmpty())
        }
        return ProseViewerRequest(
            source = source,
            configuration = ProseViewerConfiguration(
                configJson = props?.stringOrNull("configJson") ?: "{}",
                themeJson = props?.stringOrNull("themeJson"),
                imagePolicyJson = props?.stringOrNull("imagePolicyJson"),
                imagesEnabled = props?.booleanOrDefault("imagesEnabled", true) ?: true,
                collapsesWhenEmpty = props?.booleanOrDefault("collapsesWhenEmpty", true) ?: true
            ),
            attachmentRevision = revisions.attachmentRevision,
            nativeFontRevision = revisions.nativeFontRevision,
            fontEnvironmentRevision = props?.longOrZero("fontEnvironmentRevision") ?: 0,
            tableGeometryRevision = revisions.tableGeometryRevision,
            tableGeometryPolicy = revisions.tableGeometryPolicy,
            tableMeasurementViewportHeightPx = if (revisions.tableGeometryPolicy ==
                TableGeometryPolicy.EAGER
            ) {
                0
            } else {
                viewportHeight
            }
        )
    }

    private fun reconcile(view: PreparedProseDrawingView, state: ViewState) {
        val request = state.requestOrNull() ?: run {
            state.releaseGeneration(view)
            return
        }
        // `adopt` is the authoritative commit boundary. Releasing G1 here
        // would race a G2 Yoga handoff and blank a valid mounted fallback.
        installCachedLayout(view)
    }

    private fun surfaceToken(data: ReadableMap): FabricSurfaceToken? {
        val surfaceId = data.longOrZero("surfaceId").toInt()
        val componentTag = data.longOrZero("componentTag").toInt()
        return if (surfaceId > 0 &&
            componentTag > 0
        ) {
            FabricSurfaceToken(surfaceId, componentTag)
        } else {
            null
        }
    }

    private fun ReadableMap.stringOrNull(key: String): String? =
        if (hasKey(key) && !isNull(key)) getString(key) else null

    private fun ReadableMap.booleanOrDefault(key: String, default: Boolean): Boolean =
        if (hasKey(key) && !isNull(key)) getBoolean(key) else default

    private fun ReadableMap.longOrZero(key: String): Long =
        if (!hasKey(key) || isNull(key)) 0 else getDouble(key).toLong().coerceAtLeast(0)

    private fun ReadableMap.fabricRevisionsOrNull(
        nativeLeaseHandle: Long = 0
    ): FabricStateRevisions? {
        val attachmentRevision = longOrNull("attachmentRevision") ?: return null
        val nativeFontRevision = longOrNull("nativeFontRevision") ?: return null
        // State's optional decimal representation is exact. The hot native
        // measurement path receives this same handle as a JNI jlong above.
        val stateHandle = stringOrNull("leaseHandle")?.toLongOrNull()?.takeIf { it > 0 } ?: 0L
        val handle = stateHandle.takeIf { it > 0 } ?: nativeLeaseHandle
        if (nativeLeaseHandle > 0 && stateHandle > 0 &&
            stateHandle != nativeLeaseHandle
        ) {
            return null
        }
        return FabricStateRevisions(
            attachmentRevision,
            nativeFontRevision,
            handle,
            longOrZero("tableGeometryRevision"),
            TableGeometryPolicy.entries.firstOrNull {
                it.stateValue.toLong() ==
                    longOrNull("tableGeometryPolicy")
            }
                ?: TableGeometryPolicy.EAGER
        )
    }

    private fun ReadableMap.longOrNull(key: String): Long? =
        if (!hasKey(key) || isNull(key)) null else getDouble(key).toLong().coerceAtLeast(0)

    internal data class FabricStateRevisions(
        val attachmentRevision: Long,
        val nativeFontRevision: Long,
        val leaseHandle: Long,
        val tableGeometryRevision: Long = 0,
        val tableGeometryPolicy: TableGeometryPolicy = TableGeometryPolicy.EAGER
    )

    internal class ViewState(
        var sourceKind: String = "json",
        var source: String = "",
        var configJson: String = "{}",
        var themeJson: String? = null,
        var imagePolicyJson: String? = null,
        var imagesEnabled: Boolean = true,
        var collapsesWhenEmpty: Boolean = true,
        var fontEnvironmentRevision: Long = 0,
        var revisions: FabricStateRevisions? = null,
        var stateWrapper: StateWrapper? = null,
        var generation: FabricGenerationToken? = null,
        // This is independent from the generation lease: an accepted props
        // replacement can release the lease before the next Yoga pass, while
        // the mounted sidecar is still owned by this exact Fabric token.
        private var sidecarGeneration: FabricGenerationToken? = null,
        val errorReporter: FabricErrorReporter = FabricErrorReporter(),
        private val replacementAccessibilityTransaction: FabricReplacementAccessibilityTransaction =
            FabricReplacementAccessibilityTransaction(),
        private val createStateMap: () -> WritableMap = { Arguments.createMap() },
        val imagePipeline: ViewerImagePipeline = ViewerImagePipeline(),
        private val viewportHeight: () -> Int = { 0 }

    ) {
        var tableMeasurements: ProgressiveTableMeasurementController? = null
        var tableAnchor: ProgressiveTableScrollAnchor? = null
        var pendingTableGeneration: String? = null
        var pendingTableReveal: Pair<String, Int>? = null
        private var pendingFontRevision = 0L
        private var atomArtifact: PreparedProseLayout? = null
        private var atomArtifactGeneration: FabricGenerationToken? = null
        private var lastAtomProjection: String? = null
        fun requestOrNull(): ProseViewerRequest? = revisions?.let { revisions ->
            ProseViewerRequest(
                source = if (sourceKind ==
                    "html"
                ) {
                    ProseViewerSource.Html(source)
                } else {
                    ProseViewerSource.Json(source)
                },
                configuration = ProseViewerConfiguration(
                    configJson,
                    themeJson,
                    imagePolicyJson,
                    imagesEnabled,
                    collapsesWhenEmpty
                ),
                attachmentRevision = revisions.attachmentRevision,
                nativeFontRevision = revisions.nativeFontRevision,
                fontEnvironmentRevision = fontEnvironmentRevision,
                tableGeometryRevision = revisions.tableGeometryRevision,
                tableGeometryPolicy = revisions.tableGeometryPolicy,
                tableMeasurementViewportHeightPx = if (revisions.tableGeometryPolicy ==
                    TableGeometryPolicy.EAGER
                ) {
                    0
                } else {
                    viewportHeight()
                }
            )
        }

        fun replaceStateWrapper(next: StateWrapper, nextRevisions: FabricStateRevisions?) {
            if (stateWrapper !== next) stateWrapper?.destroyState()
            stateWrapper = next
            val prior = revisions
            revisions = nextRevisions?.let { incoming ->
                val leaseHandle = incoming.leaseHandle.takeIf { it > 0 }
                    ?: prior?.leaseHandle
                    ?: 0
                if (leaseHandle > 0 && prior?.leaseHandle == leaseHandle) {
                    incoming.copy(
                        attachmentRevision = maxOf(
                            incoming.attachmentRevision,
                            prior.attachmentRevision
                        ),
                        nativeFontRevision = maxOf(
                            incoming.nativeFontRevision,
                            prior.nativeFontRevision
                        ),
                        leaseHandle = leaseHandle,
                        tableGeometryRevision = maxOf(
                            incoming.tableGeometryRevision,
                            prior.tableGeometryRevision
                        ),
                        tableGeometryPolicy = if (incoming.tableGeometryRevision >
                            prior.tableGeometryRevision
                        ) {
                            incoming.tableGeometryPolicy
                        } else {
                            prior.tableGeometryPolicy
                        }
                    )
                } else {
                    incoming.copy(leaseHandle = leaseHandle)
                }
            }
            if (pendingFontRevision > 0 && revisions != null) {
                pendingFontRevision = 0
                val current = requireNotNull(revisions)
                publishRevisions(
                    current.copy(
                        nativeFontRevision = current.nativeFontRevision + 1,
                        tableGeometryPolicy = TableGeometryPolicy.EAGER
                    )
                )
            }
        }

        private var attachmentRevisions = ViewerAttachmentRevisionState()
        val fontEnvironment = ViewerFontEnvironment()
        private var visibleRect: android.graphics.Rect = android.graphics.Rect()

        fun beginImages(
            view: PreparedProseDrawingView,
            artifact: PreparedProseLayout,
            request: ProseViewerRequest
        ) {
            // The semantic reset happens when props/state are accepted, before
            // Yoga can prepare a replacement. Mount binds only this artifact's
            // ordinal descriptors and must preserve a permitted revision.
            attachmentRevisions.admit(artifact.imageAttachments.size)
            fontEnvironment.activate()
            imagePipeline.begin(
                request.semanticGenerationIdentity,
                request.configuration.imagesEnabled,
                ImageLoadingPolicy.fromJson(request.configuration.imagePolicyJson),
                imageOwnerIdentity(request)
            )
        }

        /** Phase one of Fabric image setup: no artifact is required yet. */
        fun beginSemanticImageGeneration(view: PreparedProseDrawingView) {
            val request = requestOrNull() ?: return
            if (!attachmentRevisions.beginSemanticGeneration(
                    request.semanticGenerationIdentity
                )
            ) {
                return
            }
            clearTableMeasurements()
            imagePipeline.cancel()
            view.clearImageLeases()
        }

        fun bindFabricAttachmentState(generation: FabricGenerationToken) {
            attachmentRevisions = FabricAttachmentSidecars.state(generation) ?: attachmentRevisions
        }

        fun recordIntrinsicSize(
            attachment: ViewerImageAttachment,
            width: Int,
            height: Int
        ): Boolean = attachmentRevisions.recordIntrinsicSize(
            attachment.id,
            attachment.ordinal,
            width,
            height,
            attachment.declaredSize
        )

        fun recordResourceFailure(ordinal: Int): Boolean =
            attachmentRevisions.recordResourceFailure(ordinal)

        internal fun retainedSurfaceBytesForTesting(view: PreparedProseDrawingView): Long {
            val layout = view.preparedLayout?.retainedBytes ?: 0L
            val sidecar = attachmentRevisions.retainedPublicationBytesForTesting.toLong()
            val tablePresentation = view.tablePresentationRetainedBytesForTesting
            val pixels = view.retainedImagePixelsBytesForTesting
            return listOf(layout, sidecar, tablePresentation, pixels).fold(0L) { total, value ->
                if (value > 0 && total > Long.MAX_VALUE - value) Long.MAX_VALUE else total + value
            }
        }

        fun requestVisibleImages(view: PreparedProseDrawingView, visible: android.graphics.Rect) {
            visibleRect = android.graphics.Rect(visible)
            val artifact = view.preparedLayout ?: return
            imagePipeline.updateVisibleRect(visibleRect, artifact.imageAttachments)
        }

        private fun imageOwnerIdentity(request: ProseViewerRequest): String = generation?.let {
            "${it.surface.surfaceId}\u0000${it.surface.componentTag}\u0000${it.leaseHandle}\u0000${it.generationIdentity}"
        } ?: request.generationIdentity

        fun requestVisibleImages(
            visible: android.graphics.Rect,
            attachments: List<ViewerImageAttachment>
        ) {
            visibleRect = android.graphics.Rect(visible)
            imagePipeline.updateVisibleRect(visibleRect, attachments)
        }

        fun publishAttachmentRevision() {
            val current = revisions ?: return
            publishRevisions(
                current.copy(
                    attachmentRevision = current.attachmentRevision + 1,
                    tableGeometryPolicy = TableGeometryPolicy.EAGER
                )
            )
        }

        fun publishFontRevision(revision: Long) {
            if (revision <= 0) return
            val current = revisions
            if (current == null) {
                pendingFontRevision = maxOf(pendingFontRevision, revision)
                return
            }
            publishRevisions(
                current.copy(
                    nativeFontRevision = current.nativeFontRevision + 1,
                    tableGeometryPolicy = TableGeometryPolicy.EAGER
                )
            )
        }

        fun publishTableGeometryRevision(revision: Long, policy: TableGeometryPolicy) {
            val current = revisions ?: return
            publishRevisions(
                current.copy(tableGeometryRevision = revision, tableGeometryPolicy = policy)
            )
        }

        private fun publishRevisions(next: FabricStateRevisions) {
            val current = revisions
            if (current == next) return
            tableMeasurements?.cancel()
            revisions = next
            stateWrapper?.updateState(
                createStateMap().apply {
                    putDouble("attachmentRevision", next.attachmentRevision.toDouble())
                    putDouble("nativeFontRevision", next.nativeFontRevision.toDouble())
                    putDouble("tableGeometryRevision", next.tableGeometryRevision.toDouble())
                    putInt("tableGeometryPolicy", next.tableGeometryPolicy.stateValue)
                }
            )
        }

        private fun clearTableMeasurements() {
            tableMeasurements?.install(null)
            tableAnchor = null
            pendingTableGeneration = null
            pendingTableReveal = null
        }

        fun releaseGeneration(view: PreparedProseDrawingView) {
            clearTableMeasurements()
            generation?.let(PreparedProseLayoutRegistry.shared::releaseFabricGeneration)
            generation = null
            atomArtifact = null
            atomArtifactGeneration = null
            lastAtomProjection = null
            releaseSidecarOwnership()
            imagePipeline.cancel()
            replacementAccessibilityTransaction.finishWithoutMountedReplacement(view)
            view.clearImageLeases()
            view.install(null)
        }

        fun installMountedReplacement(view: PreparedProseDrawingView, ticket: PreparedMountTicket) {
            replacementAccessibilityTransaction.installMountedReplacement(view, ticket)
        }

        fun installAtomArtifact(generation: FabricGenerationToken, artifact: PreparedProseLayout) {
            atomArtifactGeneration = generation
            atomArtifact = artifact
            lastAtomProjection = null
        }

        fun ownsAtomArtifact(
            generation: FabricGenerationToken,
            artifact: PreparedProseLayout
        ): Boolean = this.generation == generation &&
            PreparedProseLayoutRegistry.shared.isFabricLeaseActive(generation) &&
            revisions?.leaseHandle == generation.leaseHandle &&
            atomArtifactGeneration == generation && atomArtifact === artifact

        fun atomProjectionChanged(projection: String): Boolean = lastAtomProjection != projection

        fun recordAtomProjection(projection: String) {
            lastAtomProjection = projection
        }

        fun finishWithoutMountedReplacement(view: PreparedProseDrawingView) {
            replacementAccessibilityTransaction.finishWithoutMountedReplacement(view)
        }

        fun adopt(surface: FabricSurfaceToken, request: ProseViewerRequest): FabricGenerationToken {
            val handle = revisions?.leaseHandle ?: 0L
            require(handle > 0) { "Fabric mount attempted without an exact native lease handle." }
            val next = FabricGenerationToken(surface, request.generationIdentity, handle)
            // This is the state/props commit boundary. Permit the canonical
            // incoming generation before releasing any prior owner or trying
            // to acquire: delayed G1 Yoga callbacks are now inert, while a
            // G2 measurement already in flight remains eligible to finish.
            PreparedProseLayoutRegistry.shared.activateFabricGeneration(next)
            val previousSidecar = sidecarGeneration
            if (previousSidecar != null && previousSidecar != next) {
                // The view may already carry another Fabric tag by the time
                // this callback runs. Remove only the sidecar token recorded
                // for its former owner, never one reconstructed from the view.
                PreparedProseLayoutRegistry.shared.releaseFabricGeneration(previousSidecar)
            }
            sidecarGeneration = next
            if (generation != null && generation != next) {
                PreparedProseLayoutRegistry.shared.releaseFabricGeneration(generation!!)
            }
            generation = next
            return next
        }

        fun release() {
            clearTableMeasurements()
            // A replacement keeps mounted G1 alive while G2 is pending or
            // failed. Recycling is terminal for the exact state-family
            // handle, so sweep every owner lease after marking it inactive
            // rather than releasing only G2 through active-generation checks.
            val terminalOwner = generation?.let { FabricLeaseOwner(it.surface, it.leaseHandle) }
                ?: sidecarGeneration?.let { FabricLeaseOwner(it.surface, it.leaseHandle) }
            terminalOwner?.let { owner ->
                PreparedProseLayoutRegistry.shared.deactivateFabricLease(
                    owner.surface,
                    owner.leaseHandle
                )
            }
            generation = null
            sidecarGeneration = null
            atomArtifact = null
            atomArtifactGeneration = null
            lastAtomProjection = null
            imagePipeline.cancel()
            fontEnvironment.deactivate()
            attachmentRevisions.reset()
            stateWrapper?.destroyState()
            stateWrapper = null
            revisions = null
            errorReporter.reset()
        }

        fun ownsFabricSurface(surfaceId: Int): Boolean =
            generation?.surface?.surfaceId == surfaceId ||
                sidecarGeneration?.surface?.surfaceId == surfaceId

        private fun releaseSidecarOwnership() {
            val sidecar = sidecarGeneration ?: return
            // Clear only the state incarnation recorded for this view. A
            // stale recycled H1 must not remove H2 merely because Fabric has
            // reused the same surface/component tag.
            sidecarGeneration = null
            PreparedProseLayoutRegistry.shared.releaseFabricGeneration(sidecar)
        }
    }

    companion object {
        const val REACT_CLASS = "PreparedProseViewer"
        private const val EVENT_ERROR = "topError"
        private const val EVENT_PRESS_LINK = "topPressLink"
        private const val EVENT_PRESS_MENTION = "topPressMention"
        private const val EVENT_PRESS_INLINE_NODE = "topPressInlineNode"
        private val atomPresentationSequence = AtomicLong(0)

        private fun nextAtomPresentationSequence(): String? {
            while (true) {
                val previous = atomPresentationSequence.get()
                if (previous == Long.MAX_VALUE) return null
                if (atomPresentationSequence.compareAndSet(previous, previous + 1)) {
                    return (previous + 1).toString()
                }
            }
        }
    }
}

/**
 * Fabric direct event carrying an already-built payload. Every viewer event
 * reports a discrete outcome, so coalescing stays off: two link presses or two
 * distinct resource failures on one view must both reach JS.
 */
private class PreparedProseViewerEvent(
    surfaceId: Int,
    viewTag: Int,
    private val name: String,
    private val payload: WritableMap
) : Event<PreparedProseViewerEvent>(surfaceId, viewTag) {
    override fun getEventName(): String = name

    override fun getEventData(): WritableMap = payload

    override fun canCoalesce(): Boolean = false
}

/**
 * Makes replacement accessibility notification ownership explicit. A removed
 * old subtree is announced by either the final mounted artifact or, if Fabric
 * cannot mount it, by the removal itself—never by both.
 */
internal class FabricReplacementAccessibilityTransaction {
    private enum class NotificationOwner {
        NONE,
        FINAL_INSTALL,
        REMOVED_SUBTREE
    }

    private var notificationOwner = NotificationOwner.NONE

    fun clearReplacing(view: PreparedProseDrawingView) {
        if (view.preparedLayout == null) return
        view.install(
            null,
            announceAccessibilitySubtree = false,
            preserveTablePresentationForReplacement = true
        )
        notificationOwner = NotificationOwner.FINAL_INSTALL
    }

    fun installMountedReplacement(view: PreparedProseDrawingView, ticket: PreparedMountTicket) {
        installMountedReplacement(
            view,
            ticket.artifact,
            ticket.contentOriginXPx,
            ticket.contentOriginYPx
        )
    }

    fun installMountedReplacement(view: PreparedProseDrawingView, artifact: PreparedProseLayout) {
        installMountedReplacement(view, artifact, 0, 0)
    }

    private fun installMountedReplacement(
        view: PreparedProseDrawingView,
        artifact: PreparedProseLayout,
        contentOriginXPx: Int,
        contentOriginYPx: Int
    ) {
        view.install(
            artifact,
            announceAccessibilitySubtree = notificationOwner != NotificationOwner.REMOVED_SUBTREE,
            contentOriginXPx = contentOriginXPx,
            contentOriginYPx = contentOriginYPx
        )
        notificationOwner = NotificationOwner.NONE
    }

    fun finishWithoutMountedReplacement(view: PreparedProseDrawingView) {
        view.discardPendingTableReplacement()
        if (notificationOwner != NotificationOwner.FINAL_INSTALL) return
        view.announceAccessibilitySubtreeChanged()
        notificationOwner = NotificationOwner.REMOVED_SUBTREE
    }
}

/** Small lifecycle seam that guarantees Fabric emits one error per request generation. */
internal class FabricErrorReporter {
    private var reportedGenerationIdentity: String? = null

    fun shouldReport(generationIdentity: String): Boolean {
        if (reportedGenerationIdentity == generationIdentity) return false
        reportedGenerationIdentity = generationIdentity
        return true
    }

    fun reset() {
        reportedGenerationIdentity = null
    }
}
