import SwiftUI

struct CancellationSurveySheet: View {
    enum Context {
        case managingTrial(expiration: Date?)
        case cancelled

        var isManagingTrial: Bool {
            if case .managingTrial = self { return true }
            return false
        }
    }

    let context: Context
    let onFinished: () -> Void

    @Environment(AppModel.self) private var app
    @State private var selected: CancelReason?
    @State private var details = ""
    @State private var anonymous = true
    @State private var isSubmitting = false
    @State private var errorText: String?

    private enum CancelReason: String, CaseIterable, Identifiable {
        case price = "cancel_price"
        case time = "cancel_time"
        case content = "cancel_content"
        case hard = "cancel_hard"
        case curious = "cancel_curious"
        case other = "cancel_other"

        var id: String { rawValue }

        var title: String {
            switch self {
            case .price: "Too expensive"
            case .time: "Not enough time to try"
            case .content: "Content wasn’t for me"
            case .hard: "App felt confusing"
            case .curious: "Just exploring the free trial"
            case .other: "Something else"
            }
        }
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: Spacing.l) {
                    Text(context.isManagingTrial
                         ? "Considering ending your trial?"
                         : "What made you cancel your trial?")
                        .font(.title2.weight(.bold))

                    if context.isManagingTrial {
                        Text("You can share a reason or go straight to your subscription settings.")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }

                    VStack(spacing: Spacing.s) {
                        ForEach(CancelReason.allCases) { reason in
                            Button {
                                Haptics.selection()
                                selected = reason
                            } label: {
                                Label(reason.title, systemImage: selected == reason ? "checkmark.circle.fill" : "circle")
                                    .frame(maxWidth: .infinity, minHeight: 48, alignment: .leading)
                                    .padding(.horizontal, Spacing.m)
                                    .background(Color.fieldFill, in: RoundedRectangle(cornerRadius: Radius.card))
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(selected == reason ? .isSelected : [])
                        }
                    }

                    TextField("Anything else? (optional)", text: $details, axis: .vertical)
                        .lineLimit(2...5)
                        .padding(Spacing.m)
                        .background(Color.fieldFill, in: RoundedRectangle(cornerRadius: Radius.card))

                    Toggle("Keep my feedback anonymous", isOn: $anonymous)
                        .tint(Color.jojoOrange)
                    Text("Jojo can reply in Messages with Jojo, even when your feedback is anonymous.")
                        .font(.caption)
                        .foregroundStyle(.secondary)

                    if let errorText {
                        Text(errorText).font(.footnote).foregroundStyle(.red)
                    }

                    Button(isSubmitting ? "Sending…" : context.isManagingTrial ? "Send and continue" : "Send feedback") {
                        Task { await submit() }
                    }
                    .buttonStyle(PrimaryButtonStyle(isEnabled: selected != nil && !isSubmitting))
                    .disabled(selected == nil || isSubmitting)
                }
                .padding(Spacing.l)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(Color.canvas.ignoresSafeArea())
            .navigationTitle("Trial feedback")
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                Button(context.isManagingTrial ? "Continue to subscriptions" : "Not now", action: onFinished)
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .padding(.horizontal, Spacing.l)
                    .background(Color.canvas)
                    .disabled(isSubmitting)
            }
        }
        .presentationDragIndicator(.visible)
        .interactiveDismissDisabled(isSubmitting)
    }

    @MainActor
    private func submit() async {
        guard let selected, !isSubmitting else { return }
        isSubmitting = true
        defer { isSubmitting = false }
        let detail = details.trimmingCharacters(in: .whitespacesAndNewlines)
        let note = context.isManagingTrial ? "Considering cancellation" : "Trial cancelled"
        let message = detail.isEmpty ? note : "\(note). \(detail)"
        let ok = await InsightsService.shared.submitFeedback(
            enjoyed: nil,
            category: selected.rawValue,
            message: message,
            appUserId: app.purchases.appUserId,
            source: "cancellation",
            anonymous: anonymous
        )
        guard ok else {
            errorText = "Couldn't send your feedback. You can retry or continue."
            return
        }
        switch context {
        case .managingTrial(let expiration):
            app.markCancellationSurveyHandled(expiration: expiration)
        case .cancelled:
            app.markCancellationSurveyHandled()
        }
        track("cancellation_survey_submitted", props: [
            "reason": selected.rawValue,
            "context": context.isManagingTrial ? "manage_subscription" : "cancelled",
        ])
        onFinished()
    }
}
