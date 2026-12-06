package com.apollohg.editor

import org.junit.Test
import org.junit.runner.RunWith
import org.robolectric.RobolectricTestRunner
import org.robolectric.annotation.Config
import org.robolectric.annotation.GraphicsMode

@RunWith(RobolectricTestRunner::class)
@Config(sdk = [34])
@GraphicsMode(GraphicsMode.Mode.NATIVE)
class InlineNodeEdgeWrapTest {
    private val paths = InlineNodeLayoutPath.EDITOR_PATHS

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

    @Test
    fun `edges stay attached inside the separation windows`() =
        assertEdgesStayAttachedInsideTheSeparationWindows(paths)

    @Test
    @Config(sdk = [34], qualifiers = "xxxhdpi")
    fun `edges stay attached inside the separation windows at xxxhdpi`() =
        assertEdgesStayAttachedInsideTheSeparationWindows(paths)

    @Test
    fun `aligned paragraphs keep edges attached without overflow`() =
        assertAlignedParagraphsKeepEdgesAttachedWithoutOverflow(paths)

    @Test
    @Config(sdk = [34], qualifiers = "xxxhdpi")
    fun `aligned paragraphs keep edges attached without overflow at xxxhdpi`() =
        assertAlignedParagraphsKeepEdgesAttachedWithoutOverflow(paths)

    @Test
    fun `edges stay attached at every width across the sweep fixtures`() =
        assertEdgesStayAttachedAtEveryWidthAcrossTheSweepFixtures(paths)

    @Test
    @Config(sdk = [34], qualifiers = "xxxhdpi")
    fun `edges stay attached at every width across the sweep fixtures at xxxhdpi`() =
        assertEdgesStayAttachedAtEveryWidthAcrossTheSweepFixtures(paths)

    @Test
    fun `paragraph without edge spans is built once with its break strategy`() =
        assertParagraphWithoutEdgeSpansIsBuiltOnceWithItsBreakStrategy(paths)

    @Test
    @Config(sdk = [34], qualifiers = "xxxhdpi")
    fun `paragraph without edge spans is built once with its break strategy at xxxhdpi`() =
        assertParagraphWithoutEdgeSpansIsBuiltOnceWithItsBreakStrategy(paths)

    @Test
    fun `paragraph with leading margin breaks like one with the same text widths`() =
        assertParagraphWithLeadingMarginBreaksLikeOneWithTheSameTextWidths(paths)

    @Test
    @Config(sdk = [34], qualifiers = "xxxhdpi")
    fun `paragraph with leading margin breaks like one with the same text widths at xxxhdpi`() =
        assertParagraphWithLeadingMarginBreaksLikeOneWithTheSameTextWidths(paths)
}
