import SwiftUI

/// What the fiche asks before marking several episodes at once.
enum EpisodeMarkQuestion {
    case season(id: String, choices: SeasonMarkChoices)
    case upTo(WatchedUpToPlan)

    static func titleKey(_ choices: SeasonMarkChoices) -> String {
        switch choices {
        case .watched: "detail.season.markWatched"
        case .unwatched: "detail.season.markUnwatched"
        case .both: "detail.season.mark"
        }
    }
}

enum EpisodeMarkAnswer {
    case season(id: String, played: Bool)
    case upTo(WatchedUpToPlan)
}

/// Hosts the question. On the page, never on a card: a lazy row drops the
/// presentation of a card it recycles.
struct EpisodeMarkQuestionHost: ViewModifier {
    /// Kept once answered, so the text does not change while it fades out.
    let question: EpisodeMarkQuestion?
    @Binding var isPresented: Bool
    let onAnswer: (EpisodeMarkAnswer) -> Void
    @Environment(LocalizationManager.self) private var loc

    func body(content: Content) -> some View {
        content.serverConfirmation(
            title, isPresented: $isPresented, presenting: question
        ) { question in
            switch question {
            case .season(let id, let choices):
                if choices != .unwatched {
                    Button(loc.localized("detail.season.confirmWatched")) { onAnswer(.season(id: id, played: true)) }
                }
                if choices != .watched {
                    Button(loc.localized("detail.season.confirmUnwatched")) { onAnswer(.season(id: id, played: false)) }
                }
            case .upTo(let plan):
                Button(loc.localized("detail.markUpTo.confirm")) { onAnswer(.upTo(plan)) }
            }
            Button(loc.localized("action.cancel"), role: .cancel) {}
        } message: { question in
            switch question {
            case .season(_, let choices): Text(loc.localized(EpisodeMarkQuestion.titleKey(choices) + ".message"))
            case .upTo(let plan): Text(loc.counted("detail.markUpTo.message", plan.changedCount))
            }
        }
    }

    private var title: String {
        switch question {
        case .season(_, let choices): loc.localized(EpisodeMarkQuestion.titleKey(choices))
        case .upTo, nil: loc.localized("detail.markUpTo")
        }
    }
}
