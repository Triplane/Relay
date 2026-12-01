import SwiftUI
import Testing
@testable import Relay

struct ChatBubbleShapeTests {
    /// A one-line bubble: its body's height is twice the corner radius, with the tail below it.
    private static let oneLine = CGRect(
        x: 0, y: 0, width: 100, height: ChatBubbleShape.cornerRadius * 2 + ChatBubbleShape.tailOverhang
    )

    @Test func tailStaysInsideTheShapesRect() {
        let bounds = ChatBubbleShape().path(in: Self.oneLine).boundingRect
        #expect(bounds.minX >= Self.oneLine.minX - 0.01)
        #expect(bounds.maxX <= Self.oneLine.maxX + 0.01)
        #expect(bounds.maxY <= Self.oneLine.maxY + 0.01)
        // The tail reaches the bottom of the rect.
        #expect(abs(bounds.maxY - Self.oneLine.maxY) < 0.01)
    }

    @Test func tailCurlsFromTheBottomTrailingCorner() {
        let path = ChatBubbleShape().path(in: Self.oneLine)
        let bodyBottom = Self.oneLine.maxY - ChatBubbleShape.tailOverhang
        #expect(path.contains(CGPoint(x: Self.oneLine.maxX - 9, y: bodyBottom + 3.5)))
        #expect(!path.contains(CGPoint(x: Self.oneLine.maxX - 2, y: bodyBottom + 3.5)))
        #expect(!path.contains(CGPoint(x: Self.oneLine.minX + 9, y: bodyBottom + 3.5)))
    }

    /// The body and tail overlap, and opposite windings would cut a hole where they do.
    @Test func overlapOfBodyAndTailIsFilled() {
        let path = ChatBubbleShape().path(in: Self.oneLine)
        let bodyBottom = Self.oneLine.maxY - ChatBubbleShape.tailOverhang
        #expect(path.contains(CGPoint(x: Self.oneLine.maxX - 12, y: bodyBottom - 0.25)))
    }

    @Test func cornersAreRounded() {
        let path = ChatBubbleShape().path(in: CGRect(x: 0, y: 0, width: 200, height: 120))
        #expect(!path.contains(CGPoint(x: 1, y: 1)))
        #expect(path.contains(CGPoint(x: ChatBubbleShape.cornerRadius, y: 1)))
    }

    @Test func tinyRectsDoNotProduceInvalidGeometry() {
        for rect in [CGRect.zero, CGRect(x: 0, y: 0, width: 3, height: 3)] {
            let bounds = ChatBubbleShape().path(in: rect).boundingRect
            #expect(bounds.width.isFinite)
            #expect(bounds.height.isFinite)
        }
    }
}
