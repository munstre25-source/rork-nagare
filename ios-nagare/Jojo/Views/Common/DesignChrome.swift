import SwiftUI

/// Kiku-style For You / Explore switch, centered on the top edge.
struct CenteredModeSwitch: View {
    static let feedRowHeight: CGFloat = 38

    var forYouSelected: Bool
    var onForYou: () -> Void
    var onExplore: () -> Void
    var underlineHeight: CGFloat = 3
    var onVideo = false
    var showsDivider = false

    var body: some View {
        HStack(spacing: 0) {
            mode("For You", selected: forYouSelected, action: onForYou)
            Rectangle()
                .fill(showsDivider ? (onVideo ? Color.white.opacity(0.35) : Color.secondary.opacity(0.30)) : .clear)
                .frame(width: 1, height: 12)
                .frame(width: 22)
                .accessibilityHidden(true)
                .allowsHitTesting(false)
            mode("Explore", selected: !forYouSelected, action: onExplore)
        }
        .accessibilityElement(children: .contain)
    }

    private func mode(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        let isActive = selected
        return Button {
            Haptics.selection()
            action()
        } label: {
            VStack(spacing: 4) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .hidden()
                    .overlay {
                        Text(title)
                            .font(.subheadline.weight(isActive ? .semibold : .regular))
                            .foregroundStyle(onVideo ? Color.white.opacity(isActive ? 1 : 0.78)
                                                     : (isActive ? Color.primary : Color.secondary))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                            .accessibilityHidden(true)
                    }
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
                Capsule()
                    .fill(isActive ? (onVideo ? Color.videoControlAccent : Color.sakuraPink) : Color.clear)
                    .frame(width: showsDivider ? 48 : 36, height: underlineHeight)
            }
            .frame(minHeight: 44)
        }
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Explore home segments from the design boards: For You, Explore, My Path.
struct ExploreSegmentBar: View {
    enum Segment: Hashable {
        case forYou, explore, myPath
    }

    var selection: Segment
    var onForYou: () -> Void
    var onExplore: () -> Void
    var onMyPath: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            chip("For You", selected: selection == .forYou, action: onForYou)
            chip("Explore", selected: selection == .explore, action: onExplore)
            chip("My Path", selected: selection == .myPath, action: onMyPath)
        }
        .padding(4)
        .background(Color.card.opacity(0.9), in: Capsule())
        .overlay(Capsule().strokeBorder(Color.cardStroke, lineWidth: 1))
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button {
            Haptics.selection()
            action()
        } label: {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.72))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
                .padding(.horizontal, 10)
                .frame(maxWidth: .infinity, minHeight: 36)
                .background {
                    if selected { Capsule().fill(Color.sakuraFill) }
                }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// Equal segments inside one capsule, used on Vocab and Search.
struct OrangePillBar<Item: Hashable>: View {
    let items: [Item]
    @Binding var selection: Item
    let title: (Item) -> String

    var body: some View {
        HStack(spacing: 4) {
            ForEach(items, id: \.self) { item in
                let selected = selection == item
                Button {
                    Haptics.selection()
                    withAnimation(.snappy) { selection = item }
                } label: {
                    Text(title(item))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(selected ? Color.white : Color.primary.opacity(0.72))
                        .lineLimit(1)
                        .minimumScaleFactor(0.65)
                        .padding(.horizontal, 8)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background {
                            if selected { Capsule().fill(Color.sakuraFill) }
                        }
                }
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        .padding(4)
        .background(Color.card, in: Capsule())
        .overlay(Capsule().strokeBorder(Color.cardStroke, lineWidth: 1))
    }
}

struct JLPTBadge: View {
    let level: String

    private var tint: Color {
        switch level.uppercased() {
        case "N5": Color(hex: "#E85D8C")
        case "N4": Color(hex: "#3BA55D")
        case "N3": Color(hex: "#3B82F6")
        case "N2": Color(hex: "#8B5CF6")
        default: Color(hex: "#D97706")
        }
    }

    var body: some View {
        Text(level.uppercased().hasPrefix("JLPT") ? level.uppercased() : "JLPT \(level.uppercased())")
            .font(.caption2.weight(.bold))
            .foregroundStyle(tint)
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(tint.opacity(0.14), in: Capsule())
    }
}

struct DesignSearchField: View {
    @Binding var text: String
    var placeholder: String
    var focused: FocusState<Bool>.Binding? = nil

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
            field
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.secondary)
                        .frame(width: 36, height: 36)
                }
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 14)
        .padding(.trailing, 6)
        .frame(minHeight: 48)
        .background(Color.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.cardStroke, lineWidth: 1)
        )
    }

    @ViewBuilder
    private var field: some View {
        if let focused {
            TextField(placeholder, text: $text)
                .focused(focused)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .lineLimit(1)
        } else {
            TextField(placeholder, text: $text)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
                .lineLimit(1)
        }
    }
}
