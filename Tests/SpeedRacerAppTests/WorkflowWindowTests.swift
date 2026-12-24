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

    private func key(_ kind: NSEvent.EventType, _ characters: String, code: UInt16, flags: NSEvent.ModifierFlags = []) -> NSEvent? {
        NSEvent.keyEvent(with: kind, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: windowNumber,
                         context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code)
    }

    func press(_ characters: String, code: UInt16 = 0) {
        for kind in [NSEvent.EventType.keyDown, .keyUp] {
            guard let event = key(kind, characters, code: code) else { continue }
            sendEvent(event)
        }
    }

    func pressReturn() { press("\r", code: 36) }

    /// Command-Return, which the app hands to the window as a shortcut before anything is typed with it.
    @discardableResult
    func pressCommandReturn() -> Bool {
        guard let event = key(.keyDown, "\r", code: 36, flags: .command) else { return false }
        return performKeyEquivalent(with: event)
    }

    /// The boxes for several lines that can be typed in.
    var boxes: [NSTextView] { all(NSTextView.self).filter { $0.isEditable && !$0.isFieldEditor } }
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
            let box = try #require(window.boxes.first)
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

    /// The app's window with its views, out of sight, with keys pressed in it.
    @MainActor
    @Suite struct Frame {
        private let place: WorkflowPlace
        private var app: AppState { place.app }
        init() async throws { place = try await WorkflowPlace() }

        private func open() async throws -> TypingWindow { try await open(MainView()) }

        private func open(_ view: some View) async throws -> TypingWindow {
            _ = NSApplication.shared
            let window = TypingWindow(contentRect: NSRect(x: -20000, y: -20000, width: 1080, height: 700), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = NSHostingView(rootView: view.environment(app).frame(width: 1080, height: 700))
            window.orderFrontRegardless()
            try await settle()
            return window
        }

        private func settle() async throws { try await Task.sleep(for: .milliseconds(400)) }

        /// A chat with nothing in it, and a model to chat with.
        private func startChat() throws -> UUID {
            let writer = try place.addWriter("writer")
            app.settings.selectedModelPath = writer.id
            app.newConversation()
            app.section = .chat
            return try #require(app.selectedConversationID)
        }

        @Test func returnStartsANewLineInAMessageAndCommandReturnSendsIt() async throws {
            let chat = try startChat()
            let window = try await open()
            let box = try #require(window.boxes.first)
            // The box is ready to be typed in without a click.
            #expect(window.firstResponder === box)
            #expect(window.makeFirstResponder(box))
            for letter in "Dear Ada," { window.press(String(letter)) }
            window.pressReturn()
            for letter in "thank you." { window.press(String(letter)) }
            try await settle()
            #expect(box.string == "Dear Ada,\nthank you." && app.currentConversation?.messages.isEmpty == true)

            #expect(window.pressCommandReturn())
            try await settle()
            #expect(app.conversations.first { $0.id == chat }?.messages.first?.content == "Dear Ada,\nthank you." && box.string.isEmpty)
            app.stopGenerating()
            for _ in 0..<100 where app.generatingConversationID != nil { try await Task.sleep(for: .milliseconds(50)) }
            window.orderOut(nil)
            app.deleteConversation(chat)
            await app.server(.chat).stop()
        }

        @Test func aViewIsFoundAsItWasLeft() async throws {
            let chat = try startChat()
            let window = try await open()
            let box = try #require(window.boxes.first)
            #expect(window.makeFirstResponder(box))
            for letter in "half a thought" { window.press(String(letter)) }
            try await settle()
            let inSight = box.convert(box.bounds, to: nil)

            // Another view takes its place. The message is out of sight and out of reach there, and keys no longer go to it.
            app.show(.automations)
            try await settle()
            let content = try #require(window.contentView)
            #expect(!content.bounds.intersects(box.convert(box.bounds, to: nil)) && window.firstResponder !== box)
            window.press("x")
            #expect(window.pressCommandReturn() == false)
            try await settle()
            #expect(app.conversations.first { $0.id == chat }?.messages.isEmpty == true)

            app.show(.chat)
            try await settle()
            #expect(window.boxes.contains { $0 === box } && box.string == "half a thought" && box.convert(box.bounds, to: nil) == inSight)
            #expect(window.firstResponder === box)
            window.orderOut(nil)
            app.deleteConversation(chat)
        }

        @Test func everyModelThatKeepsAPersonAndSceneIsOfferedForAStartingPicture() async throws {
            let plain = try place.addPainter("plain", family: .sdxl)
            let keepers = [try place.addPainter("small", family: .flux2Klein4B), try place.addPainter("large", family: .flux2Klein9B),
                           try place.addPainter("editor", family: .qwenImageEdit)]
            let images = app.images
            images.startFrom(try place.addPicture("a woman in a cafe"))
            images.select(plain)
            // Only the part of Images beside the gallery: the whole window reads the models on disk again, and these are not there.
            // The menus are drawn by SwiftUI and cannot be pressed from here, so this goes by what they are filled from.
            let window = try await open(ImagesContent())

            // A model that cannot keep them draws over the picture. Every model that can is there to turn to, not the first alone.
            #expect(images.basis(for: plain)?.use == .redraw && images.modelsThatKeep == keepers)
            images.keep(with: keepers[1])
            try await settle()
            #expect(app.selectedImageModel == keepers[1] && images.basis(for: keepers[1])?.use == .keep)

            // One that was drawing over the picture keeps its person and scene when it is chosen for that.
            images.startingPoint?.use = .redraw
            images.keep(with: keepers[0])
            #expect(app.selectedImageModel == keepers[0] && images.basis(for: keepers[0])?.use == .keep)
            images.keep(with: keepers[2])
            try await settle()
            #expect(app.selectedImageModel == keepers[2] && images.basis(for: keepers[2])?.use == .keep)

            // One that is taken off this Mac is no longer offered.
            images.installed.removeAll { $0 == keepers[1] }
            #expect(images.modelsThatKeep == [keepers[0], keepers[2]])
            window.orderOut(nil)
            images.clearStartingPoint()
            images.installed.removeAll()
        }

        @Test func theWindowTurnsToEachViewAndIsNamedAfterIt() async throws {
            let window = try await open()
            for section in AppSection.allCases {
                app.show(section)
                try await settle()
                #expect(window.title == (section == .chat ? app.currentConversation?.title : section.title), "\(section)")
            }
            // The buttons at the top, pressed as a click presses them.
            func find(in view: NSView) -> NSSegmentedControl? { (view as? NSSegmentedControl) ?? view.subviews.lazy.compactMap(find).first }
            let buttons = try #require(window.toolbar?.items.lazy.compactMap { $0.view.flatMap(find) }.first)
            // Chat models and image models are behind one button, which is the one lit for either.
            #expect(buttons.segmentCount == 5 && (0..<5).map { buttons.label(forSegment: $0) } == ["Chat", "Images", "Workflows", "Automations", "Models"])
            #expect(app.section == .imageModels && buttons.selectedSegment == 4)
            buttons.selectedSegment = 2
            #expect(buttons.sendAction(buttons.action, to: buttons.target))
            try await settle()
            #expect(app.section == .workflows && window.title == "Workflows")
            // It leads back to whichever kind of model was looked at last.
            buttons.selectedSegment = 4
            #expect(buttons.sendAction(buttons.action, to: buttons.target))
            try await settle()
            #expect(app.section == .imageModels && window.title == "Image Models")
            app.show(.models)
            try await settle()
            #expect(buttons.selectedSegment == 4)
            buttons.selectedSegment = 0
            #expect(buttons.sendAction(buttons.action, to: buttons.target))
            buttons.selectedSegment = 4
            #expect(buttons.sendAction(buttons.action, to: buttons.target))
            try await settle()
            #expect(app.section == .models && window.title == "Models")
            app.show(.chat)
            try await settle()
            #expect(buttons.selectedSegment == 0)
            window.orderOut(nil)
        }
    }
}
