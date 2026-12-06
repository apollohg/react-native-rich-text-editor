package com.apollohg.editor.viewer

import com.apollohg.editor.InlineNodeLayoutPath
import com.apollohg.editor.assertEdgeAdvancesExactlyItsWidthAndAddsNoHeight
import com.apollohg.editor.assertEdgeSpanLeavesFontMetricsOfItsLineUnchanged
import com.apollohg.editor.assertEndEdgeStaysWithLastNodeCharacter
import com.apollohg.editor.assertStartEdgeStaysWithFirstNodeCharacter
import com.apollohg.editor.assertUnbreakableNodeTextWiderThanTheLineKeepsEdgesAttached
import com.apollohg.editor.assertWrapIsAllowedBeforeStartEdgeAndAfterEndEdge
import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class InlineNodeEdgeWrapViewerTest {
    private val paths = listOf(InlineNodeLayoutPath.VIEWER_PARAGRAPH)

    @Test
    fun `start edge stays with first node character`() =
        assertStartEdgeStaysWithFirstNodeCharacter(paths)

    @Test
    fun `end edge stays with last node character`() = assertEndEdgeStaysWithLastNodeCharacter(paths)

    @Test
    fun `wrap is allowed before start edge and after end edge`() =
        assertWrapIsAllowedBeforeStartEdgeAndAfterEndEdge(paths)

    @Test
    fun `edge advances exactly its width and adds no height`() =
        assertEdgeAdvancesExactlyItsWidthAndAddsNoHeight(paths)

    @Test
    fun `unbreakable node text wider than the line keeps edges attached`() =
        assertUnbreakableNodeTextWiderThanTheLineKeepsEdgesAttached(paths)

    @Test
    fun `edge span leaves font metrics of its line unchanged`() =
        assertEdgeSpanLeavesFontMetricsOfItsLineUnchanged(paths)
}
