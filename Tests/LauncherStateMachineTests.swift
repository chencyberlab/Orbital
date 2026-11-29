import Foundation

@MainActor
func runLauncherStateMachineTests() {
    let runner = TestRunner.shared

    runner.suite("LauncherStateMachine") {
        runner.test("normal open, folder transition, and close lifecycle") {
            var sm = LauncherStateMachine()
            assertEqual(sm.state, .hidden)
            assertEqual(sm.toggleAction(), .open)
            assertFalse(sm.allowsItemActivation)

            let openToken = sm.beginOpen()
            assertEqual(sm.state, .opening)
            assertTrue(sm.allowsItemActivation, "User should be able to select during entrance animation")
            assertEqual(sm.toggleAction(), .close)

            assertTrue(sm.completeOpen(token: openToken))
            assertEqual(sm.state, .visible)

            let folderToken = sm.beginFolderTransition()!
            assertEqual(sm.state, .transitioning)
            assertFalse(sm.allowsItemActivation, "Prevent duplicate activations during folder transition")

            assertTrue(sm.completeFolderTransition(token: folderToken))
            assertEqual(sm.state, .visible)

            let closeToken = sm.beginClose()!
            assertEqual(sm.state, .closing)
            assertFalse(sm.allowsItemActivation)
            assertEqual(sm.toggleAction(), .open, "Hotkey during closing reverses to open")

            assertTrue(sm.completeClose(token: closeToken))
            assertEqual(sm.state, .hidden)
        }

        runner.test("rapid toggle cancels closing and stale close completion never hides reopened launcher") {
            var sm = LauncherStateMachine()
            let t1 = sm.beginOpen()
            assertTrue(sm.completeOpen(token: t1))

            let closeToken = sm.beginClose()!
            assertEqual(sm.state, .closing)

            // User presses hotkey rapidly before exit finishes -> reverses to opening!
            let reopenToken = sm.beginOpen()
            assertEqual(sm.state, .opening)
            assertTrue(reopenToken > closeToken)

            // Stale exit completion arrives late -> MUST be rejected!
            assertFalse(sm.completeClose(token: closeToken))
            assertEqual(sm.state, .opening, "Stale close handler must NEVER hide reopened launcher")

            assertTrue(sm.completeOpen(token: reopenToken))
            assertEqual(sm.state, .visible)
        }

        runner.test("rapid close during opening rejects stale open completion") {
            var sm = LauncherStateMachine()
            let openToken = sm.beginOpen()
            let closeToken = sm.beginClose()!

            assertFalse(sm.completeOpen(token: openToken))
            assertEqual(sm.state, .closing)
            assertTrue(sm.completeClose(token: closeToken))
            assertEqual(sm.state, .hidden)
        }

        runner.test("100 rapid toggle cycles leave state clean and tokens strictly monotonic") {
            var sm = LauncherStateMachine()
            var lastToken: UInt64 = 0
            for _ in 0..<100 {
                let openTok = sm.beginOpen()
                assertTrue(openTok > lastToken)
                lastToken = openTok
                let closeTok = sm.beginClose()!
                assertTrue(closeTok > lastToken)
                lastToken = closeTok
                assertTrue(sm.completeClose(token: closeTok))
            }
            assertEqual(sm.state, .hidden)
        }
    }
}
