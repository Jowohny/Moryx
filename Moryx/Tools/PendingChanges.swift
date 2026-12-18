import Foundation

/// Ask-first changes from the last turn, by confirm card id. Nothing runs until Confirm all; a new request or
/// Moryx closing drops them.
@MainActor final class PendingChanges {
    static let shared = PendingChanges()

    private var batches: [UUID: [PendingChange]] = [:]

    var isEmpty: Bool { batches.isEmpty }

    func add(_ changes: [PendingChange]) -> ConfirmCard {
        let card = ConfirmCard(id: UUID(), lines: changes.map {
            ConfirmCard.Line(text: $0.line.text, kind: $0.line.kind, status: .waiting, icon: $0.line.icon)
        }, resolved: false)
        batches[card.id] = changes
        return card
    }

    /// Runs the changes in order, marking each line done or failed, then sets the caption.
    /// The 8B doesn't run again.
    func confirm(_ id: UUID) async {
        guard let changes = batches.removeValue(forKey: id) else { return }
        update(id) { $0.resolved = true }
        var allDone = true
        let conversation = ConversationMemory.shared.id
        for (index, change) in changes.enumerated() {
            var ok = true
            do {
                // Inside the conversation's id, so the store keeps its short ids (outside any, it resets them).
                let result = try await ToolTurn.$id.withValue(conversation) { try await change.apply() }
                ConversationMemory.shared.addResult(change: change.line.text, output: result)
                if let card = await change.card?(result) { HarnessModel.shared.cards.append(card) }
            } catch { ok = false }
            allDone = allDone && ok
            update(id) { $0.lines[index].status = ok ? .done : .failed }
            setStep(change.stepID) { $0.status = ok ? .done : .failed; if ok { $0.summary = TurnRunner.confirmedStep } }
        }
        // Moryx closed or a new request started meanwhile: its card is gone, so leave the caption alone.
        guard update(id, { _ in }) else { return }
        ConversationMemory.shared.setOutcome(allDone ? "confirmed" : "some failed")
        HarnessModel.shared.caption = Caption(speaker: .moryx, text: allDone ? TurnRunner.confirmedLine : TurnRunner.partialLine)
    }

    func cancel(_ id: UUID) {
        guard let changes = batches.removeValue(forKey: id) else { return }
        update(id) { $0.resolved = true }
        // Cancelled changes never ran: their waiting steps go (a failed step would read "Couldn't finish").
        let steps = Set(changes.compactMap(\.stepID))
        HarnessModel.shared.toolSteps.removeAll { steps.contains($0.id) }
        ConversationMemory.shared.setOutcome("cancelled")
        HarnessModel.shared.caption = Caption(speaker: .moryx, text: TurnRunner.cancelledLine)
    }

    func dropAll() { batches.removeAll() }

    private func setStep(_ id: UUID?, _ edit: (inout ToolStep) -> Void) {
        let model = HarnessModel.shared
        guard let i = model.toolSteps.firstIndex(where: { $0.id == id }) else { return }
        edit(&model.toolSteps[i])
    }

    /// Edits the confirm card with this id in `HarnessModel.cards`. False when it's no longer shown.
    @discardableResult
    private func update(_ id: UUID, _ edit: (inout ConfirmCard) -> Void) -> Bool {
        let model = HarnessModel.shared
        guard let index = model.cards.firstIndex(where: {
            if case let .confirm(c) = $0.content { c.id == id } else { false }
        }), case var .confirm(card) = model.cards[index].content else { return false }
        edit(&card)
        model.cards[index].content = .confirm(card)
        return true
    }
}
