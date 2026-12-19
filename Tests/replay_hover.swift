import Foundation

// Replay-first deterministic verification of DeckHoverGeometry (part-the-deck bidirectional model).
// Run: swiftc Sources/Altimeter/Model.swift Tests/replay_hover.swift -o /tmp/altimeter-hover-replay && /tmp/altimeter-hover-replay && rm -f /tmp/altimeter-hover-replay

@main
enum HoverReplay {
    static func assertEq<T: Equatable>(_ actual: T, _ expected: T, _ label: String) {
        if actual != expected {
            fputs("FAIL [\(label)]: expected \(expected), got \(actual)\n", stderr)
            exit(1)
        }
        print("OK [\(label)] -> \(actual)")
    }

    /// Verifies fixed-point stability: once a pointer position transitions to `expectedID`,
    /// re-evaluating at the exact same pointer coordinate MUST stay on `expectedID` (zero oscillation).
    static func assertStableTransition(
        _ g: DeckHoverGeometry,
        x: CGFloat,
        ids: [String],
        from current: String?,
        to expected: String,
        _ label: String
    ) {
        let p = CGPoint(x: x, y: 80)
        let first = g.resolveHover(point: p, deckHeight: 222, orderedIDs: ids, currentHoveredID: current)
        assertEq(first, .lock(expected), "\(label) (step 1)")
        let second = g.resolveHover(point: p, deckHeight: 222, orderedIDs: ids, currentHoveredID: expected)
        assertEq(second, .lock(expected), "\(label) (fixed-point stability)")
    }

    static func main() {
        let g = DeckHoverGeometry.standard
        let ids = (0..<12).map { "card-\($0)" } // 12 tasks (> 5 visible)

        // 1. Strict monotonic z-order across all 5 visible slots
        let zs = (0...4).map { g.zIndex(effectiveDepth: $0, isPeeling: false, peelingAbove: true) }
        assertEq(zs, [30.0, 29.0, 28.0, 27.0, 26.0], "z-order strict monotonic")

        // 2. BACKWARD traversal (right -> left): card-1 -> card-2 -> card-3 -> card-4 (all fixed-point stable!)
        assertStableTransition(g, x: 248, ids: ids, from: nil, to: "card-1", "enter card-1 from rest")
        assertStableTransition(g, x: 160, ids: ids, from: "card-1", to: "card-1", "read card-1 peeking title")
        assertStableTransition(g, x: 100, ids: ids, from: "card-1", to: "card-2", "move backward to shifted card-2 spine")
        assertStableTransition(g, x: 72,  ids: ids, from: "card-2", to: "card-3", "move backward to shifted card-3 spine")
        assertStableTransition(g, x: 44,  ids: ids, from: "card-3", to: "card-4", "move backward to shifted card-4 spine")

        // 3. FORWARD traversal (left -> right): card-4 -> card-3 -> card-2 -> card-1 -> front (all fixed-point stable!)
        assertStableTransition(g, x: 190, ids: ids, from: "card-4", to: "card-3", "move forward to resting card-3 spine")
        assertStableTransition(g, x: 218, ids: ids, from: "card-3", to: "card-2", "move forward to resting card-2 spine")
        assertStableTransition(g, x: 248, ids: ids, from: "card-2", to: "card-1", "move forward to resting card-1 spine")

        // 4. Exit boundaries cleanly clear
        assertEq(g.resolveHover(point: CGPoint(x: 270, y: 80), deckHeight: 222, orderedIDs: ids, currentHoveredID: "card-1"), .clear, "enter front card clears hover")
        assertEq(g.resolveHover(point: CGPoint(x: 20, y: 80), deckHeight: 222, orderedIDs: ids, currentHoveredID: "card-4"), .clear, "exit left of card-4 clears hover")

        print("ALL BIDIRECTIONAL PART-THE-DECK CHECKPOINTS PASSED")
    }
}
