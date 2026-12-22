import Foundation
import Testing
@testable import SpeedRacer
@testable import SpeedRacerCore

/// Who goes first, and who waits for whom, when models do not fit in memory together. A share of 0.6 is too much for two.
extension WorkflowCenterTests {
    @MainActor
    @Suite struct Turns {
        private let place: WorkflowPlace
        private var center: WorkflowCenter { place.center }
        private var app: AppState { place.app }
        private var engines: StandInEngines { place.engines }
        init() async throws { place = try await WorkflowPlace() }

        /// Adds an automation that uses `model`, or else whichever is chosen for chat.
        private func addAutomation(_ model: InstalledModel? = nil) -> Automation {
            var automation = Automation(name: "Test", instruction: "Say hello.")
            automation.modelPath = model?.id
            app.automations.save(automation)
            return automation
        }

        private func addWorkflow(_ models: [InstalledModel]) throws -> Workflow {
            try place.add(Workflow(name: "Texts", kind: .other, steps: models.map { WorkflowStep(kind: .writeText, modelPath: $0.id, instruction: "Write.", texts: [.start]) }))
        }

        private func addWorkflow(_ painter: InstalledImageModel, pictures: Int = 1) throws -> Workflow {
            try place.add(Workflow(name: "Postcards", kind: .images, steps: (0..<pictures).map { _ in
                WorkflowStep(kind: .makePicture, modelPath: painter.id, instruction: "A harbor")
            }))
        }

        /// Sends a message in a new chat.
        private func send() -> UUID {
            app.newConversation()
            app.send("Hello")
            return app.selectedConversationID!
        }

        private func reply(in chat: UUID) -> ChatMessage? { app.conversations.first { $0.id == chat }?.messages.last }

        private func isAnswered(_ chat: UUID) -> Bool { reply(in: chat)?.error == nil && reply(in: chat)?.content == "A lighthouse at dusk" }

        /// Waits until nothing is going on any more, and checks that nothing is still held.
        private func finish() async throws {
            // Looked at twice, since it is quiet for an instant between two automations.
            for _ in 0..<2 {
                try await place.until {
                    app.generatingConversationID == nil && !app.images.isWorking && center.working == nil && app.automations.working == nil && app.automations.queuedCount == 0
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            #expect(app.waiting.isEmpty && app.claims.isEmpty && app.chatEngineLoans.isEmpty && app.automations.engineUser == nil && app.chatWait == nil)
        }

        /// Leaves an image model loaded that nobody is using.
        private func leaveLoaded(_ painter: InstalledImageModel) async throws {
            app.settings.images.selectedModelPath = painter.id
            app.images.generate("A harbor")
            try await finish()
            #expect(app.images.engine.loadedModelPath == painter.id)
        }

        /// What the models were asked for, in order.
        private var asked: [String] { engines.log.filter { $0.hasPrefix("asked") || $0.hasPrefix("drawing") }.map { String($0.split(separator: " ")[1]) } }

        // MARK: In line

        @Test func aMessageGoesBeforeTheNextAutomation() async throws {
            let chat = try place.addWriter("chat", share: 0.6), other = try place.addWriter("other", share: 0.6)
            app.settings.selectedModelPath = chat.id
            let automation = addAutomation(other)
            defer { app.automations.delete(automation.id) }
            engines.hold(.writing)
            for _ in 0..<3 { app.automations.runNow(automation.id) }
            try await place.until { engines.count("asked other") == 1 }
            let message = send()
            try await place.until { app.chatWait == "Waiting: an automation is running" }
            engines.release(.writing)
            try await finish()
            // It has its answer after the run that was going. The two that were in line go on after that.
            #expect(isAnswered(message) && asked == ["other", "chat", "other", "other"], "\(engines.log)")
            #expect(app.automations.runs(for: automation.id).allSatisfy { $0.status == .finished } && engines.loadedTogether.allSatisfy { $0.count == 1 })

            // One that is set off once the chat has its model does not take it away.
            #expect(isAnswered(send()) == false)
            try await finish()
            app.automations.runNow(automation.id)
            try await finish()
            let run = app.automations.runs(for: automation.id).first
            #expect(run?.status == .failed && run?.detail?.hasPrefix("Not enough memory to load other while chat is loaded for chat.") == true, "\(run?.detail ?? "")")
            #expect(app.engine.loadedModelPath == chat.id)
        }

        @Test func aMessageGoesBeforeAWorkflowsNextStep() async throws {
            let chat = try place.addWriter("chat", share: 0.6), first = try place.addWriter("first", share: 0.6), second = try place.addWriter("second", share: 0.6)
            app.settings.selectedModelPath = chat.id
            engines.hold(.writing)
            let id = center.run(try addWorkflow([first, second]), with: .init(text: "Birds"))
            try await place.until { !center.draft.isEmpty }
            let message = send()
            try await place.until { app.chatWait == "Waiting: a workflow is running" }
            #expect(engines.count("start chat") == 0)
            engines.release(.writing)
            #expect(try await place.finished(id).status == .finished)
            try await finish()
            #expect(isAnswered(message) && asked == ["first", "chat", "second"], "\(engines.log)")
        }

        /// A workflow that comes later does not get in between, even though the message waits for something else.
        @Test func aMessageGoesBeforeAWorkflowThatWantsTheSameRoom() async throws {
            let chat = try place.addWriter("chat", share: 0.6), other = try place.addWriter("other", share: 0.6)
            app.settings.selectedModelPath = chat.id
            let automation = addAutomation(other)
            defer { app.automations.delete(automation.id) }
            engines.hold(.writing)
            app.automations.runNow(automation.id)
            try await place.until { engines.count("asked other") == 1 }
            let message = send()
            try await place.until { app.waiting[.chat] == NoRoom(user: .automation) }
            let id = center.run(try addWorkflow(try place.addPainter("drawer", share: 0.6)), with: .init())
            try await place.until { center.working?.stage == "Waiting: a chat answer is being written" }
            engines.release(.writing)
            #expect(try await place.finished(id).status == .finished)
            try await finish()
            #expect(isAnswered(message) && asked == ["other", "chat", "drawer"], "\(engines.log)")
        }

        /// The two fit in memory beside each other, and the chat's model beside neither. Were they to go on in turns, it would wait for all they do.
        @Test func aMessageWithTwoInItsWayComesNext() async throws {
            let chat = try place.addWriter("chat", share: 0.8), other = try place.addWriter("other", share: 0.4)
            app.settings.selectedModelPath = chat.id
            let automation = addAutomation(other)
            defer { app.automations.delete(automation.id) }
            engines.hold(.writing)
            engines.hold(.drawing)
            for _ in 0..<3 { app.automations.runNow(automation.id) }
            let id = center.run(try addWorkflow(try place.addPainter("drawer", share: 0.4), pictures: 2), with: .init())
            try await place.until { engines.count("asked other") == 1 && engines.count("drawing drawer") == 1 }
            let message = send()
            try await place.until { app.waiting[.chat] != nil }
            // The automation is done first. The next one stays in line, though it is now the workflow that the message waits for.
            engines.release(.writing)
            try await place.until { app.chatWait == "Waiting: a workflow is running" && app.waiting[.automation] != nil }
            try await Task.sleep(for: .seconds(1))
            engines.release(.drawing)
            #expect(try await place.finished(id).status == .finished)
            try await finish()
            #expect(isAnswered(message) && asked.firstIndex(of: "chat") == 2 && asked.count == 6, "\(engines.log)")
        }

        @Test func aWorkflowsPictureGoesBeforeTheNextAutomation() async throws {
            let writer = try place.addWriter("writer", share: 0.6), drawer = try place.addPainter("drawer", share: 0.6)
            app.settings.selectedModelPath = writer.id
            let automation = addAutomation()
            defer { app.automations.delete(automation.id) }
            engines.hold(.writing)
            for _ in 0..<4 { app.automations.runNow(automation.id) }
            try await place.until { engines.count("asked writer") == 1 }
            let id = center.run(try addWorkflow(drawer), with: .init())
            try await place.until { center.working?.stage == "Waiting: an automation is running" }
            engines.release(.writing)
            #expect(try await place.finished(id).status == .finished)
            try await finish()
            #expect(asked == ["writer", "drawer", "writer", "writer", "writer"] && engines.count("start writer") == 2, "\(engines.log)")
        }

        @Test func aPictureFromTheImagesWindowWaitsItsTurn() async throws {
            let writer = try place.addWriter("writer", share: 0.6), drawer = try place.addPainter("drawer", share: 0.6)
            app.settings.selectedModelPath = writer.id
            app.settings.images.selectedModelPath = drawer.id
            let automation = addAutomation()
            defer { app.automations.delete(automation.id) }
            engines.hold(.writing)
            for _ in 0..<2 { app.automations.runNow(automation.id) }
            try await place.until { engines.count("asked writer") == 1 }

            // Called off while it waits, it leaves nothing behind.
            app.images.generate("A pier")
            try await place.until { app.waiting[.picture] == NoRoom(user: .automation) }
            app.images.cancel()
            try await place.until { app.images.job == nil }
            #expect(app.images.lastError == nil && app.waiting.isEmpty)

            app.images.generate("A harbor")
            try await place.until { app.waiting[.picture] == NoRoom(user: .automation) }
            engines.release(.writing)
            try await finish()
            #expect(app.images.pictures.map(\.request.prompt) == ["A harbor"] && app.images.lastError == nil)
            #expect(asked == ["writer", "drawer", "writer"], "\(engines.log)")
        }

        @Test func aPictureFromTheImagesWindowGoesBeforeAWorkflowsNextOne() async throws {
            let drawer = try place.addPainter("drawer"), own = try place.addPainter("own"), images = app.images
            app.settings.images.selectedModelPath = own.id
            let earlier = try place.addPicture("A pier")
            engines.hold(.drawing)
            let id = center.run(try addWorkflow(drawer, pictures: 2), with: .init())
            try await place.until { engines.count("drawing drawer") == 1 }
            // The picture that was chosen stays on show, and another can be asked for.
            #expect(images.shownJob == nil && images.canGenerate)

            // Called off in line, it leaves the workflow alone.
            images.generate("A fox")
            #expect(images.shownJob?.request.prompt == "A fox" && !images.canGenerate && images.job?.workflowName == "Postcards")
            try await place.until { app.waiting[.picture] == NoRoom(user: .workflow) }
            #expect(app.users(of: .image) == [.workflow] && app.heldBytes(.image) > 0)
            images.cancel()
            try await place.until { images.nextJob == nil }
            #expect(images.selectedPictureID == earlier.id && images.lastError == nil && images.job?.workflowName == "Postcards" && app.waiting.isEmpty)

            images.generate("A fox")
            engines.release(.drawing)
            #expect(try await place.finished(id).status == .finished)
            try await finish()
            #expect(asked == ["drawer", "own", "drawer"] && images.selectedPicture?.request.prompt == "A fox" && images.lastError == nil, "\(engines.log)")
        }

        // MARK: Who gives way

        @Test func roomIsKeptForWhoeverMadeIt() async throws {
            let chat = try place.addWriter("chat", share: 0.6), other = try place.addWriter("other", share: 0.6)
            app.settings.selectedModelPath = chat.id
            let automation = addAutomation(other)
            defer { app.automations.delete(automation.id) }
            try await leaveLoaded(try place.addPainter("drawer", share: 0.6))

            // The image engine is told to end for the message, and takes its time.
            engines.hold(.ending)
            let message = send()
            try await place.until { app.claims[.chat] != nil }
            #expect(app.images.engine.loadedModelPath == nil && app.heldBytes(.chat) > 0 && engines.count("start chat") == 0)
            app.automations.runNow(automation.id)
            try await place.until { app.automations.working?.stage == "Waiting: a chat answer is being written" }
            engines.release(.ending)
            try await finish()
            #expect(isAnswered(message) && asked == ["drawer", "chat", "other"], "\(engines.log)")
        }

        @Test func aModelThatNoChatWantsMakesWayForAnAutomation() async throws {
            let old = try place.addWriter("old", share: 0.6), new = try place.addWriter("new", share: 0.6)
            app.settings.selectedModelPath = old.id
            let chats = addAutomation(), own = addAutomation(old)
            defer { for automation in [chats, own] { app.automations.delete(automation.id) } }

            // Another model is chosen while an answer is being written, which is left to finish.
            engines.hold(.writing)
            let message = send()
            try await place.until { engines.count("asked old") == 1 }
            app.select(new)
            engines.release(.writing)
            try await finish()
            #expect(isAnswered(message) && app.engine.loadedModelPath == old.id)
            // What uses the chat's model puts the new one where the old one was.
            app.automations.runNow(chats.id)
            try await finish()
            #expect(app.automations.runs(for: chats.id).first?.status == .finished && app.engine.loadedModelPath == new.id)

            // Nobody has chatted with that one yet, so an automation with a model of its own can have its room.
            app.automations.runNow(own.id)
            try await finish()
            #expect(app.automations.runs(for: own.id).first?.status == .finished && app.engine.loadedModelPath == nil)
            #expect(engines.loadedTogether == [["old"], ["new"], ["old"]], "\(engines.log)")
        }

        @Test func anAutomationWaitsWhenItsModelFitsBesideTheChats() async throws {
            let chat = try place.addWriter("chat", share: 0.2), own = try place.addWriter("own", share: 0.5), drawer = try place.addPainter("drawer", share: 0.55)
            app.settings.selectedModelPath = chat.id
            app.settings.images.selectedModelPath = drawer.id
            let automation = addAutomation(own)
            defer { app.automations.delete(automation.id) }
            engines.hold(.writing)
            engines.hold(.drawing)
            let message = send()
            try await place.until { engines.count("asked chat") == 1 }
            app.images.generate("A harbor")
            try await place.until { engines.count("drawing drawer") == 1 }
            app.automations.runNow(automation.id)
            // It is the picture that is in its way, not the chat.
            try await place.until { app.automations.working?.stage == "Waiting: a picture is being made" }
            engines.release(.drawing)
            engines.release(.writing)
            try await finish()
            #expect(app.automations.runs(for: automation.id).first?.status == .finished && isAnswered(message))
        }

        // MARK: One engine for two

        @Test func aMessageSharesTheModelThatAJobIsLoading() async throws {
            let chat = try place.addWriter("chat", share: 0.6)
            app.settings.selectedModelPath = chat.id
            try await leaveLoaded(try place.addPainter("drawer", share: 0.6))
            engines.hold(.ending)
            let id = center.run(try addWorkflow([chat]), with: .init(text: "Birds"))
            try await place.until { app.claims[.chat] != nil }
            let message = send()
            try await place.until { app.chatWait == "Waiting: a workflow is running" }
            engines.release(.ending)
            #expect(try await place.finished(id).status == .finished)
            try await finish()
            #expect(isAnswered(message) && engines.count("start chat") == 1 && app.chatModelSince != nil)
        }

        @Test func aMessageThatWaitsBehindAJobSaysSo() async throws {
            let chat = try place.addWriter("chat")
            app.settings.selectedModelPath = chat.id
            engines.hold(.writing)
            let id = center.run(try addWorkflow([chat]), with: .init(text: "Birds"))
            try await place.until { !center.draft.isEmpty }
            let message = send()
            // It is with the engine, which has the workflow's step to finish first.
            try await place.until { engines.count("asked chat") == 2 }
            #expect(app.waiting.isEmpty && app.chatWait == "Waiting: a workflow is running" && app.users(of: .chat) == [.chat, .workflow])
            // Called off before its first word, it says so.
            app.stopGenerating()
            try await place.until { app.generatingConversationID == nil }
            #expect(reply(in: message)?.error == "Stopped.")

            let next = send()
            try await place.until { engines.count("asked chat") == 3 }
            engines.release(.writing)
            #expect(try await place.finished(id).status == .finished)
            try await finish()
            #expect(isAnswered(next))
        }

        @Test func aMessageThatIsCalledOffDoesNotCountAsAChat() async throws {
            let first = try place.addWriter("first", share: 0.6), second = try place.addWriter("second", share: 0.6)
            app.settings.selectedModelPath = first.id
            let automation = addAutomation()
            defer { app.automations.delete(automation.id) }
            engines.hold(.writing)
            app.automations.runNow(automation.id)
            try await place.until { engines.count("asked first") == 1 }
            app.select(second)
            let message = send()
            try await place.until { app.waiting[.chat] == NoRoom(user: .automation) }
            app.stopGenerating()
            try await place.until { app.generatingConversationID == nil }
            #expect(reply(in: message)?.error == "Stopped.")
            engines.release(.writing)
            try await finish()
            // What the automation loaded is still the automations', to be unloaded after a while.
            #expect(app.engine.loadedModelPath == first.id && app.chatModelSince == nil && engines.count("start second") == 0)
        }

        @Test func theModelThatAnswersIsTheOneNamed() async throws {
            let big = try place.addWriter("big", share: 0.6), small = try place.addWriter("small", share: 0.1), other = try place.addWriter("other", share: 0.6)
            app.settings.selectedModelPath = big.id
            engines.hold(.writing)
            let id = center.run(try addWorkflow([other]), with: .init(text: "Birds"))
            try await place.until { !center.draft.isEmpty }
            let message = send()
            try await place.until { app.waiting[.chat] != nil }
            // One that there is room for is chosen instead.
            app.select(small)
            try await place.until { engines.count("asked small") == 1 }
            engines.release(.writing)
            #expect(try await place.finished(id).status == .finished)
            try await finish()
            #expect(isAnswered(message) && reply(in: message)?.modelName == "small" && engines.count("start big") == 0)
        }

        // MARK: Trouble

        @Test func aModelThatDoesNotLoadIsNotPutDownToOthers() async throws {
            let chat = try place.addWriter("chat", share: 0.6)
            app.settings.selectedModelPath = chat.id
            let automation = addAutomation()
            defer { app.automations.delete(automation.id) }
            try await leaveLoaded(try place.addPainter("drawer", share: 0.6))
            engines.breakModel("chat")
            engines.hold(.ending)
            let message = send()
            try await place.until { app.claims[.chat] != nil }
            app.automations.runNow(automation.id)
            try await place.until { app.waiting[.automation] != nil }
            engines.release(.ending)
            try await finish()
            let reason = "The engine could not load this model: error: the file is damaged"
            #expect(reply(in: message)?.error == reason && app.automations.runs(for: automation.id).first?.detail == reason)
        }

        @Test func quittingKeepsWhatThereIsOfAnAnswer() async throws {
            let chat = try place.addWriter("chat", share: 0.6), other = try place.addWriter("other", share: 0.6)
            app.settings.selectedModelPath = chat.id
            func saved(_ chat: UUID) -> ChatMessage? { ConversationStore.loadAll().first { $0.id == chat }?.messages.last }
            engines.hold(.writing)
            let begun = send()
            try await place.until { reply(in: begun)?.content.isEmpty == false }
            #expect(saved(begun)?.content == "")
            app.saveUnfinishedAnswer()
            #expect(saved(begun)?.content == "A lighthou" && saved(begun)?.error == nil)
            engines.release(.writing)
            try await finish()

            engines.hold(.writing)
            let id = center.run(try addWorkflow([other]), with: .init(text: "Birds"))
            try await place.until { !center.draft.isEmpty }
            let waiting = send()
            try await place.until { app.chatWait != nil }
            app.saveUnfinishedAnswer()
            #expect(saved(waiting)?.content == "" && saved(waiting)?.error == "Stopped.")
            app.stopGenerating()
            engines.release(.writing)
            #expect(try await place.finished(id).status == .finished)
            try await finish()
        }

        /// Asking what the current build is takes a moment, in which something may start.
        @Test func anEngineIsNotReplacedWhileItIsInUse() async throws {
            app.settings.selectedModelPath = try place.addWriter("chat").id
            app.settings.images.selectedModelPath = try place.addPainter("drawer").id
            defer { (app.engineInstall, app.images.engineInstall) = (.idle, .idle) }
            let newer = EngineInstaller.Release(version: "b0", assetName: "none", downloadURL: URL(string: "http://127.0.0.1:9/none")!, bytes: 1, sha256: nil)
            let refusal = EngineInstallState.failed("There is a newer build, but the engine is in use. Try again when it has finished.")

            engines.hold(.writing)
            var message: UUID?
            await app.installEngine {
                message = send()
                try await place.until { engines.count("asked chat") == 1 }
                return newer
            }
            #expect(app.engineInstall == refusal)
            engines.release(.writing)
            try await finish()
            #expect(message.map(isAnswered) == true)

            engines.hold(.drawing)
            await app.images.installEngine {
                app.images.generate("A harbor")
                try await place.until { engines.count("drawing drawer") == 1 }
                return newer
            }
            #expect(app.images.engineInstall == refusal)
            engines.release(.drawing)
            try await finish()
            #expect(app.images.pictures.count == 1 && app.images.lastError == nil)
        }
    }
}
