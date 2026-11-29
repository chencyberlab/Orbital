import Foundation

/// Pure reordering rules for live drag-and-drop in the Rings & Folders editor.
///
/// While an item is dragged, the editor shows a *preview* order produced by `moving(…)`: rows slide apart to open
/// a gap where the item will land. Dropping commits that exact position through `FolderNavigator.moveItem(at:)`.
enum RingDragReorder {
    struct Position: Equatable {
        let ringIndex: Int
        let itemIndex: Int
    }

    static func locate(_ itemID: UUID, in rings: [OrbitalRing]) -> Position? {
        for (ringIndex, ring) in rings.enumerated() {
            if let itemIndex = ring.items.firstIndex(where: { $0.id == itemID }) {
                return Position(ringIndex: ringIndex, itemIndex: itemIndex)
            }
        }
        return nil
    }

    /// Moves `draggedID` as the pointer enters a drop target.
    ///
    /// - Over another item: the dragged item takes that item's slot (dragging down places it after the target,
    ///   dragging up places it before), which works the same within a ring and across rings.
    /// - Over a ring's background (`targetID == nil`): moves the item to the end of that ring, but only when it
    ///   comes from a different ring, so the gaps between rows don't make it jump to the end of its own ring.
    ///
    /// - Returns: The reordered rings, or `nil` when nothing changes.
    static func moving(
        _ draggedID: UUID,
        in rings: [OrbitalRing],
        toRing ringID: UUID,
        over targetID: UUID?
    ) -> [OrbitalRing]? {
        guard let source = locate(draggedID, in: rings),
              let destinationRing = rings.firstIndex(where: { $0.id == ringID }) else {
            return nil
        }
        var result = rings

        guard let targetID else {
            guard source.ringIndex != destinationRing else { return nil }
            let item = result[source.ringIndex].items.remove(at: source.itemIndex)
            result[destinationRing].items.append(item)
            return result
        }

        guard targetID != draggedID,
              let targetIndex = rings[destinationRing].items.firstIndex(where: { $0.id == targetID }) else {
            return nil
        }
        if source.ringIndex == destinationRing {
            result[destinationRing].items.move(
                fromOffsets: IndexSet(integer: source.itemIndex),
                toOffset: targetIndex > source.itemIndex ? targetIndex + 1 : targetIndex
            )
        } else {
            let item = result[source.ringIndex].items.remove(at: source.itemIndex)
            result[destinationRing].items.insert(item, at: targetIndex)
        }
        return result
    }
}
