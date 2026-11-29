import Foundation

@MainActor
func runFolderNavigatorTests() {
    let runner = TestRunner.shared

    runner.suite("FolderNavigator & Hierarchy") {
        let leafApp = OrbitalItem.application(name: "Terminal", bundleIdentifier: "com.apple.Terminal", path: "/System/Applications/Utilities/Terminal.app")
        let grandChildPage = OrbitalPage(name: "Deep Tools", rings: [OrbitalRing(name: "Inner", items: [leafApp])])
        let grandChildItem = OrbitalItem.folder(page: grandChildPage)

        let devPage = OrbitalPage(name: "Development", rings: [OrbitalRing(name: "Inner", items: [grandChildItem])])
        let devItem = OrbitalItem.folder(page: devPage)

        let siblingPage = OrbitalPage(name: "Productivity", rings: [OrbitalRing(name: "Inner", items: [])])
        let siblingItem = OrbitalItem.folder(page: siblingPage)

        let rootRing = OrbitalRing(name: "Inner Ring", items: [devItem, siblingItem])
        let rootPage = OrbitalPage(name: "Root", rings: [rootRing])

        runner.test("navigation stack pushes, tracks breadcrumbs, pops one level, and resets to root") {
            var nav = FolderNavigator(rootID: rootPage.id)
            assertTrue(nav.isAtRoot)
            assertEqual(nav.currentPage(in: rootPage).id, rootPage.id)

            assertTrue(nav.push(folderPageID: devPage.id, in: rootPage))
            assertFalse(nav.isAtRoot)
            assertEqual(nav.currentPage(in: rootPage).id, devPage.id)

            assertTrue(nav.push(folderPageID: grandChildPage.id, in: rootPage))
            assertEqual(nav.breadcrumbs(in: rootPage).map(\.name), ["Root", "Development", "Deep Tools"])

            // Duplicate push of ancestor is prevented
            assertFalse(nav.push(folderPageID: devPage.id, in: rootPage))

            assertEqual(nav.pop(), grandChildPage.id)
            assertEqual(nav.currentPage(in: rootPage).id, devPage.id)

            assertEqual(nav.pop(), devPage.id)
            assertTrue(nav.isAtRoot)
            assertEqual(nav.pop(), nil)

            _ = nav.push(folderPageID: devPage.id, in: rootPage)
            _ = nav.push(folderPageID: grandChildPage.id, in: rootPage)
            nav.resetToRoot(rootID: rootPage.id)
            assertTrue(nav.isAtRoot)
        }

        runner.test("reconcile trims deleted nested folders cleanly back to surviving ancestor") {
            var nav = FolderNavigator(rootID: rootPage.id)
            _ = nav.push(folderPageID: devPage.id, in: rootPage)
            _ = nav.push(folderPageID: grandChildPage.id, in: rootPage)

            var modifiedRoot = rootPage
            _ = FolderNavigator.removeItem(id: grandChildItem.id, in: &modifiedRoot)
            nav.reconcile(with: modifiedRoot)

            assertEqual(nav.currentPageID, devPage.id)
            assertEqual(nav.breadcrumbs(in: modifiedRoot).map(\.name), ["Root", "Development"])
        }

        runner.test("moving a folder into itself or a descendant is rejected with cycleForbidden") {
            var working = rootPage
            assertThrows(HierarchyMutationError.self, "Moving folder into itself must fail") {
                try FolderNavigator.moveItem(
                    itemID: devItem.id,
                    toPage: devPage.id,
                    ringID: devPage.rings[0].id,
                    in: &working
                )
            }
            assertThrows(HierarchyMutationError.self, "Moving folder into descendant must fail") {
                try FolderNavigator.moveItem(
                    itemID: devItem.id,
                    toPage: grandChildPage.id,
                    ringID: grandChildPage.rings[0].id,
                    in: &working
                )
            }
            // Tree must remain completely untouched after rejected moves
            assertEqual(working, rootPage)
        }

        runner.test("valid move across folders preserves stable UUIDs and validates cleanly") {
            var working = rootPage
            try FolderNavigator.moveItem(
                itemID: grandChildItem.id,
                toPage: siblingPage.id,
                ringID: siblingPage.rings[0].id,
                in: &working
            )

            let updatedDev = FolderNavigator.findPage(id: devPage.id, in: working)!
            let updatedSibling = FolderNavigator.findPage(id: siblingPage.id, in: working)!
            assertEqual(updatedDev.directItemCount, 0)
            assertEqual(updatedSibling.directItemCount, 1)
            assertEqual(updatedSibling.rings[0].items[0].id, grandChildItem.id)

            let cfg = OrbitalConfiguration(root: working)
            try ConfigurationValidator.validate(cfg)
        }
    }
}
