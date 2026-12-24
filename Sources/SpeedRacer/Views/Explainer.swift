import SpeedRacerCore
import SwiftUI

/// A small "i" beside a word that not everyone knows. A click shows what the word means, in a few sentences.
struct InfoButton: View {
    let term: Term
    @Environment(\.openWindow) private var openWindow
    @ViewState private var isShown = false

    init(_ term: Term) { self.term = term }

    var body: some View {
        Button {
            isShown.toggle()
        } label: {
            Image(systemName: "info.circle")
        }
        .buttonStyle(.borderless)
        .foregroundStyle(.secondary)
        .help("What this means")
        .accessibilityLabel("What “\(term.title)” means")
        .popover(isPresented: $isShown, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 8) {
                TermText(term: term)
                Button("More Words Explained…") {
                    isShown = false
                    openWindow(id: GlossaryView.windowID)
                }
                .buttonStyle(.link)
                .font(.callout)
            }
            .padding(14)
            .frame(width: 320, alignment: .leading)
        }
    }
}

/// A word and its explanation.
private struct TermText: View {
    let term: Term

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(term.title)
                .font(.headline)
            Text(term.explanation)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    /// Puts an info button after a label, for a word that wants explaining.
    func explained(_ term: Term) -> some View {
        HStack(spacing: 5) {
            self
            InfoButton(term)
        }
    }
}

/// Help → Glossary: every explained word in one list.
struct GlossaryView: View {
    static let windowID = "glossary"

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                Text("The words SpeedRacer uses, in the order you are likely to meet them.")
                    .foregroundStyle(.secondary)
                ForEach(Term.allCases) { term in
                    TermText(term: term)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(minWidth: 380, idealWidth: 460, minHeight: 320, idealHeight: 620)
    }
}
