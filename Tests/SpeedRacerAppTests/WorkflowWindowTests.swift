import AppKit
import SwiftUI
import Testing
@testable import SpeedRacer
@testable import SpeedRacerCore

/// A window out of sight that takes itself for the one being typed in.
private final class TypingWindow: NSWindow {
    override var canBecomeKey: Bool { true }
    override var isKeyWindow: Bool { true }

    /// Everything in it of one type.
    func all<T: NSView>(_ type: T.Type) -> [T] {
        func find(in view: NSView) -> [T] { ((view as? T).map { [$0] } ?? []) + view.subviews.flatMap(find) }
        return contentView.map(find) ?? []
    }

    func press(_ characters: String, code: UInt16 = 0) {
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                                               context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code) else { continue }
            sendEvent(event)
        }
    }

    func pressReturn() { press("\r", code: 36) }
}

/// The part of the Workflows window that belongs to the chosen workflow, put together as the window does it.
private struct ChosenWorkflow: View {
    @Environment(AppState.self) private var state

    var body: some View {
        if let workflow = state.workflows.selected {
            Group { if workflow.isBeingSetUp { WorkflowSetupView(workflow: workflow) } else { WorkflowDetail(workflow: workflow) } }
                .id(workflow.id)
        }
    }
}

// In the same suite as the other tests that use the app's shared state, so that they take turns.
extension WorkflowCenterTests {
    /// The window itself, out of sight, with keys pressed in it.
    @MainActor
    @Suite struct Window {
        private let place: WorkflowPlace
        /// The views use the app's own center and not the one of the place.
        private var center: WorkflowCenter { place.app.workflows }
        init() async throws { place = try await WorkflowPlace() }

        private func open(height: CGFloat = 900) async throws -> TypingWindow {
            _ = NSApplication.shared
            let window = TypingWindow(contentRect: NSRect(x: -20000, y: -20000, width: 860, height: height), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: ChosenWorkflow().environment(place.app).frame(width: 860, height: height))
            window.orderFrontRegardless()
            try await settle()
            return window
        }

        private func settle() async throws { try await Task.sleep(for: .milliseconds(400)) }

        /// Puts the caret at the end of the first box for several lines.
        private func startTyping(in window: TypingWindow) async throws {
            let box = try #require(window.all(NSTextView.self).first { $0.isEditable && !$0.isFieldEditor })
            #expect(window.makeFirstResponder(box))
            try await settle()
            box.setSelectedRange(NSRange(location: (box.string as NSString).length, length: 0))
        }

        @Test func returnStartsANewLineInATextOfSeveralLines() async throws {
            try place.addWriter("writer")
            center.add(.other)
            let id = try #require(center.selectedID), step = try #require(center.selected?.steps[0].id)
            center.updateStep(step) { $0.instruction = "Write about bees." }
            var window = try await open()
            try await startTyping(in: window)
            window.pressReturn()
            for letter in "Two pages." { window.press(String(letter)) }
            try await settle()
            // It neither presses Continue nor leaves everything selected, to be lost with the next key.
            #expect(center.page == .step(step) && center.selected?.steps[0].instruction == "Write about bees.\nTwo pages.")
            window.orderOut(nil)

            center.finishSetup(of: id)
            center.inputs[id] = .init(text: "bees")
            window = try await open()
            try await startTyping(in: window)
            window.pressReturn()
            window.press("x")
            try await settle()
            #expect(center.inputs[id]?.text == "bees\nx" && center.runs(for: id).isEmpty)
            window.orderOut(nil)
            try await center.delete(id)
        }

        @Test func thePageStaysWhileItsStepIsFilledIn() async throws {
            try place.addWriter("writer")
            try place.addPainter("editor", family: .flux2Klein4B)
            center.add(.images)
            let id = try #require(center.selectedID)
            for kind in [WorkflowStep.Kind.makePicture, .changePicture, .changePicture] { center.addStep(kind, to: id) }
            let steps = try #require(center.selected?.steps.map(\.id))
            // Another workflow is looked at, or the app is opened again. This one then opens at the first step that needs something.
            center.selectedID = nil
            center.selectedID = id
            let window = try await open()
            #expect(center.page == .step(steps[2]))
            try await startTyping(in: window)
            for letter in "make it night" {
                window.press(String(letter))
                try await Task.sleep(for: .milliseconds(40))
            }
            try await settle()
            // With its first letter the step needs nothing more, which is no reason to turn to the next one.
            #expect(center.page == .step(steps[2]) && center.selected?.steps.map(\.instruction).suffix(2) == ["make it night", ""])
            window.orderOut(nil)
            try await center.delete(id)
        }

        @Test func eachPageOpensAtItsTop() async throws {
            for number in 1...6 { try place.addWriter("writer-\(number)") }
            try place.addPainter("painter", family: .zImage)
            center.add(.images)
            let id = try #require(center.selectedID)
            center.addStep(.makePicture, to: id)
            let steps = try #require(center.selected?.steps.map(\.id))
            center.page = .step(steps[0])
            let window = try await open(height: 560)
            /// The form, which is the tallest thing that scrolls.
            func form() throws -> NSScrollView { try #require(window.all(NSScrollView.self).max { ($0.documentView?.frame.height ?? 0) < ($1.documentView?.frame.height ?? 0) }) }
            let first = try form(), top = first.contentView.bounds.minY
            let bottom = (first.documentView?.frame.height ?? 0) - first.contentView.bounds.height
            try #require(bottom > 100, "The page has to be longer than the window for this.")
            first.contentView.scroll(to: NSPoint(x: 0, y: bottom))
            first.reflectScrolledClipView(first.contentView)
            try await settle()
            center.goOn(from: 0, in: try #require(center.selected))
            try await settle()
            let second = try form()
            #expect(center.page == .step(steps[1]) && abs(second.contentView.bounds.minY - top) < 1)
            window.orderOut(nil)
            try await center.delete(id)
        }
    }
}
