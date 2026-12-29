import FlurryCore
import FlurryStore
import SwiftUI

/// The Overview's way into the Improve section: the one filled button on that page.
struct ImproveButton: View {
    let count: Int
    let action: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Button(action: action) {
                HStack(spacing: 7) {
                    Image(systemName: "lightbulb")
                    Text(count > 0 ? "Improve · \(count)" : "Improve")
                }
            }
            .buttonStyle(InverseButtonStyle())
            .accessibilityLabel(count > 0
                ? "Improve, \(count) \(count == 1 ? "finding" : "findings"). Opens where your typing is slipping."
                : "Improve. Opens where your typing is slipping.")
            Text(count > 0 ? "Where your typing is slipping, and one thing to try for each."
                           : "Where your typing is slipping, when there is something to say.")
                .font(Brand.callout).foregroundStyle(Brand.muted)
                .lineLimit(2).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
    }
}

/// Where typing is slipping, each finding with its figures and one thing to try.
struct ImproveView: View {
    @ObservedObject var model: DashboardModel
    let open: (DashboardSection) -> Void

    private var enoughData: Bool { model.improvementDays >= Improvements.minimumDaysWithData }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Improve").pageTitle()
            Text("Built from counts and timings only: the last 7 days against the 7 before, hours of the day over 30 days, long sessions over 14. A finding appears only when there is enough typing behind it and the difference is big enough to mean something. These are things to try; nothing here promises they will help.")
                .font(Brand.callout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)

            if model.improvements.isEmpty {
                Card(title: enoughData ? "Nothing stands out" : "Not enough typing yet") {
                    Text(enoughData
                        ? "Nothing stands out in the last 7 days. Nothing slipped by more than the minimums for its kind, or there was too little typing to say."
                        : "Improve needs typing on at least \(Improvements.minimumDaysWithData) of the last 14 days to compare. \(model.improvementDays) so far.")
                        .font(Brand.callout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
                }
            } else {
                ForEach(model.improvements) { item in
                    FindingCard(item: item) { perform(item.action) }
                }
            }
        }
    }

    private func perform(_ action: Improvement.Action?) {
        guard let action else { return }
        switch action {
        case .practice:
            open(.practice)
        case .shortcuts:
            // The shortcut coach card reads the Overview's period.
            model.period = .week
            open(.overview)
        case .setGoal, .changeGoal:
            open(.overview)
        case .turnOnFatigueNudge:
            model.update { $0.fatigueNudges = true }
            // The agent asks macOS for permission to notify and reports the answer a moment later.
            for delay in [1.0, 4.0, 15.0] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak model] in model?.reloadAgent() }
            }
        }
    }
}

struct FindingCard: View {
    let item: Improvement
    let act: () -> Void

    private var symbol: String {
        switch item.kind {
        case .letterPairs: return "character.textbox"
        case .accuracy: return "scope"
        case .speed: return "speedometer"
        case .timeOfDay: return "clock"
        case .shortcuts: return "keyboard"
        case .missedGoal, .noGoal: return "target"
        case .fatigue: return "battery.25"
        }
    }

    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(Brand.title3).foregroundStyle(Brand.emberText)
                .frame(width: 38, height: 38)
                .background(Brand.emberWash, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 8) {
                Text(item.title).font(Brand.headline).fixedSize(horizontal: false, vertical: true)
                Text(item.evidence).font(Brand.callout).foregroundStyle(Brand.muted).fixedSize(horizontal: false, vertical: true)
                Label {
                    Text(item.advice).fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "arrow.turn.down.right").foregroundStyle(Brand.muted)
                }
                .font(Brand.callout)
                if let action = item.action {
                    Button(action.label, action: act)
                        .buttonStyle(QuietButtonStyle())
                        .padding(.top, 2)
                        .accessibilityLabel("\(action.label): \(item.title)")
                }
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .cardSurface()
        .accessibilityElement(children: .contain)
    }
}
