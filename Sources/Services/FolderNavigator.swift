import Foundation

public enum HierarchyMutationError: Error, LocalizedError, Equatable, Sendable {
    case pageNotFound(UUID)
    case ringNotFound(UUID)
    case itemNotFound(UUID)
    case cycleForbidden(sourceFolderID: UUID, targetPageID: UUID)
    case nestingDepthExceeded(maxDepth: Int)

    public var errorDescription: String? {
        switch self {
        case .pageNotFound: return "Target page could not be found."
        case .ringNotFound: return "Target ring could not be found."
        case .itemNotFound: return "Item could not be found."
        case .cycleForbidden: return "Cannot move a folder into itself or one of its nested folders."
        case .nestingDepthExceeded(let max): return "Cannot nest folders deeper than \(max) levels."
        }
    }
}

public struct PageBreadcrumb: Identifiable, Equatable, Sendable {
    public var id: UUID { pageID }
    public let pageID: UUID
    public let name: String
}

/// Manages active page navigation stack and safe hierarchy operations across virtual folders.
public struct FolderNavigator: Equatable, Sendable {
    public private(set) var stackPageIDs: [UUID]

    public init(rootID: UUID) {
        self.stackPageIDs = [rootID]
    }

    public var isAtRoot: Bool {
        stackPageIDs.count <= 1
    }

    public var currentPageID: UUID {
        stackPageIDs.last!
    }

    public mutating func resetToRoot(rootID: UUID) {
        stackPageIDs = [rootID]
    }

    public mutating func push(folderPageID: UUID, in root: OrbitalPage) -> Bool {
        guard Self.findPage(id: folderPageID, in: root) != nil else {
            return false
        }
        guard !stackPageIDs.contains(folderPageID) else {
            return false
        }
        stackPageIDs.append(folderPageID)
        return true
    }

    @discardableResult
    public mutating func pop() -> UUID? {
        guard stackPageIDs.count > 1 else { return nil }
        return stackPageIDs.removeLast()
    }

    /// Ensures the current navigation stack remains valid after configuration edits.
    /// Trims to the deepest surviving ancestor (falling back to root).
    public mutating func reconcile(with root: OrbitalPage) {
        if stackPageIDs.first != root.id {
            stackPageIDs = [root.id]
            return
        }
        var valid: [UUID] = [root.id]
        for id in stackPageIDs.dropFirst() {
            if Self.findPage(id: id, in: root) != nil {
                valid.append(id)
            } else {
                break
            }
        }
        stackPageIDs = valid
    }

    public func currentPage(in root: OrbitalPage) -> OrbitalPage {
        for id in stackPageIDs.reversed() {
            if let found = Self.findPage(id: id, in: root) {
                return found
            }
        }
        return root
    }

    public func breadcrumbs(in root: OrbitalPage) -> [PageBreadcrumb] {
        stackPageIDs.compactMap { id in
            guard let page = Self.findPage(id: id, in: root) else { return nil }
            return PageBreadcrumb(pageID: page.id, name: page.name)
        }
    }

    // MARK: - Hierarchy Queries & Cycle-Safe Mutations

    public static func findPage(id: UUID, in page: OrbitalPage) -> OrbitalPage? {
        if page.id == id { return page }
        for ring in page.rings {
            for item in ring.items {
                if case .folder(let child) = item.kind,
                   let found = findPage(id: id, in: child) {
                    return found
                }
            }
        }
        return nil
    }

    public static func containsPage(id targetID: UUID, within subtree: OrbitalPage) -> Bool {
        findPage(id: targetID, in: subtree) != nil
    }

    public static func depth(of targetPageID: UUID, in page: OrbitalPage, currentDepth: Int = 0) -> Int? {
        if page.id == targetPageID { return currentDepth }
        for ring in page.rings {
            for item in ring.items {
                if case .folder(let child) = item.kind,
                   let found = depth(of: targetPageID, in: child, currentDepth: currentDepth + 1) {
                    return found
                }
            }
        }
        return nil
    }

    public static func maxSubtreeHeight(of page: OrbitalPage) -> Int {
        var best = 0
        for ring in page.rings {
            for item in ring.items {
                if case .folder(let child) = item.kind {
                    best = max(best, 1 + maxSubtreeHeight(of: child))
                }
            }
        }
        return best
    }

    /// Returns true iff moving `item` into `targetPageID` will not create a cycle or exceed max nesting depth.
    public static func canMoveItem(_ item: OrbitalItem, toPage targetPageID: UUID, in root: OrbitalPage) -> Result<Void, HierarchyMutationError> {
        guard let targetDepth = depth(of: targetPageID, in: root) else {
            return .failure(.pageNotFound(targetPageID))
        }
        if case .folder(let folderPage) = item.kind {
            if containsPage(id: targetPageID, within: folderPage) {
                return .failure(.cycleForbidden(sourceFolderID: folderPage.id, targetPageID: targetPageID))
            }
            let subtreeHeight = maxSubtreeHeight(of: folderPage)
            if targetDepth + 1 + subtreeHeight > ConfigurationValidator.maxFolderDepth {
                return .failure(.nestingDepthExceeded(maxDepth: ConfigurationValidator.maxFolderDepth))
            }
        }
        return .success(())
    }

    /// Updates a specific page in-place inside the tree.
    @discardableResult
    public static func updatePage(id: UUID, in root: inout OrbitalPage, transform: (inout OrbitalPage) -> Void) -> Bool {
        if root.id == id {
            transform(&root)
            return true
        }
        for rIdx in root.rings.indices {
            for iIdx in root.rings[rIdx].items.indices {
                if case .folder(var child) = root.rings[rIdx].items[iIdx].kind {
                    if updatePage(id: id, in: &child, transform: transform) {
                        root.rings[rIdx].items[iIdx].kind = .folder(child)
                        return true
                    }
                }
            }
        }
        return false
    }

    /// Removes and returns an item anywhere in the hierarchy by its item ID.
    @discardableResult
    public static func removeItem(id itemID: UUID, in page: inout OrbitalPage) -> OrbitalItem? {
        for rIdx in page.rings.indices {
            if let iIdx = page.rings[rIdx].items.firstIndex(where: { $0.id == itemID }) {
                return page.rings[rIdx].items.remove(at: iIdx)
            }
            for iIdx in page.rings[rIdx].items.indices {
                if case .folder(var child) = page.rings[rIdx].items[iIdx].kind {
                    if let removed = removeItem(id: itemID, in: &child) {
                        page.rings[rIdx].items[iIdx].kind = .folder(child)
                        return removed
                    }
                }
            }
        }
        return nil
    }

    /// Moves an existing item (application or folder) to a target page/ring/index safely with cycle prevention.
    public static func moveItem(
        itemID: UUID,
        toPage targetPageID: UUID,
        ringID targetRingID: UUID,
        at index: Int? = nil,
        in root: inout OrbitalPage
    ) throws {
        guard let item = findItem(id: itemID, in: root) else {
            throw HierarchyMutationError.itemNotFound(itemID)
        }
        guard let targetPage = findPage(id: targetPageID, in: root) else {
            throw HierarchyMutationError.pageNotFound(targetPageID)
        }
        guard targetPage.rings.contains(where: { $0.id == targetRingID }) else {
            throw HierarchyMutationError.ringNotFound(targetRingID)
        }

        if case .failure(let err) = canMoveItem(item, toPage: targetPageID, in: root) {
            throw err
        }

        var working = root
        guard let extracted = removeItem(id: itemID, in: &working) else {
            throw HierarchyMutationError.itemNotFound(itemID)
        }

        let updated = updatePage(id: targetPageID, in: &working) { page in
            guard let rIdx = page.rings.firstIndex(where: { $0.id == targetRingID }) else { return }
            let targetIndex = min(max(0, index ?? page.rings[rIdx].items.count), page.rings[rIdx].items.count)
            page.rings[rIdx].items.insert(extracted, at: targetIndex)
        }
        guard updated else {
            throw HierarchyMutationError.pageNotFound(targetPageID)
        }

        root = working
    }

    public static func findItem(id itemID: UUID, in page: OrbitalPage) -> OrbitalItem? {
        for ring in page.rings {
            for item in ring.items {
                if item.id == itemID { return item }
                if case .folder(let child) = item.kind,
                   let found = findItem(id: itemID, in: child) {
                    return found
                }
            }
        }
        return nil
    }

    /// Returns flattened outline of all pages with their nesting depth for tree navigation UI.
    public static func flattenPages(in root: OrbitalPage, depth: Int = 0) -> [(page: OrbitalPage, depth: Int)] {
        var result: [(OrbitalPage, Int)] = [(root, depth)]
        for ring in root.rings {
            for item in ring.items {
                if case .folder(let child) = item.kind {
                    result.append(contentsOf: flattenPages(in: child, depth: depth + 1))
                }
            }
        }
        return result
    }
}
