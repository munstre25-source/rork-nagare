import SwiftUI

struct StrokeOrderLesson: View {
    let strokes: [[CGPoint]]
    @State private var displayed: Int?
    @State private var replay = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 10) {
            StrokeGrid(strokes: strokes, revealed: displayed ?? strokes.count, numbered: true)
                .frame(maxWidth: 220)
                .accessibilityLabel("Stroke order diagram, \(displayed ?? strokes.count) of \(strokes.count) strokes")
            HStack {
                Button("Previous stroke", systemImage: "chevron.left") {
                    replay = 0
                    displayed = max(0, (displayed ?? strokes.count) - 1)
                }
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
                Button("Play stroke order", systemImage: "play.fill") {
                    if reduceMotion {
                        displayed = strokes.count
                    } else {
                        displayed = 0
                        replay += 1
                    }
                }
                .frame(minHeight: 44)
                Button("Next stroke", systemImage: "chevron.right") {
                    replay = 0
                    displayed = min(strokes.count, (displayed ?? 0) + 1)
                }
                .labelStyle(.iconOnly)
                .frame(minWidth: 44, minHeight: 44)
            }
            .buttonStyle(.borderless)
        }
        .frame(maxWidth: .infinity)
        .task(id: replay) {
            guard replay > 0 else { return }
            for index in strokes.indices {
                do {
                    try await Task.sleep(for: .milliseconds(280))
                    displayed = index + 1
                } catch {
                    return
                }
            }
        }
    }
}

private struct StrokeGrid: View {
    let strokes: [[CGPoint]]
    var revealed = 0
    var numbered = false
    var ink: [[CGPoint]] = []
    var pending: [CGPoint] = []

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            var guides = Path()
            guides.move(to: CGPoint(x: 0, y: center.y))
            guides.addLine(to: CGPoint(x: size.width, y: center.y))
            guides.move(to: CGPoint(x: center.x, y: 0))
            guides.addLine(to: CGPoint(x: center.x, y: size.height))
            context.stroke(guides, with: .color(.secondary.opacity(0.32)),
                           style: StrokeStyle(lineWidth: 1, dash: [4, 4]))
            for (index, stroke) in strokes.enumerated() {
                let active = index < revealed
                context.stroke(path(stroke, in: size),
                               with: .color(active ? Color.primary : Color.secondary.opacity(0.28)),
                               style: StrokeStyle(lineWidth: 3, lineCap: .round, lineJoin: .round))
                if numbered, active, let start = stroke.first {
                    let point = scaled(start, in: size)
                    context.draw(Text("\(index + 1)").font(.caption2.bold()).foregroundStyle(Color.studyAccent),
                                 at: CGPoint(x: max(6, point.x - 6), y: max(6, point.y - 8)))
                }
            }
            for stroke in ink + [pending] where !stroke.isEmpty {
                context.stroke(path(stroke, in: size), with: .color(.studyAccent),
                               style: StrokeStyle(lineWidth: 4, lineCap: .round, lineJoin: .round))
            }
        }
        .background(Color.fieldFill, in: .rect(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(Color.cardStroke))
        .aspectRatio(1, contentMode: .fit)
    }

    private func scaled(_ point: CGPoint, in size: CGSize) -> CGPoint {
        CGPoint(x: size.width * point.x, y: size.height * point.y)
    }

    private func path(_ points: [CGPoint], in size: CGSize) -> Path {
        var path = Path()
        if let first = points.first {
            let start = scaled(first, in: size)
            path.move(to: start)
            if points.count == 1 { path.addLine(to: CGPoint(x: start.x + 0.1, y: start.y)) }
            for point in points.dropFirst() { path.addLine(to: scaled(point, in: size)) }
        }
        return path
    }
}

struct WritingPracticeView: View {
    let text: String
    @State private var selection = 0
    @State private var ink: [Int: [[CGPoint]]] = [:]
    @State private var pending: [CGPoint] = []
    @State private var showGuide = true

    private var characters: [String] {
        text.map(String.init).filter { character in
            character.unicodeScalars.contains { JapaneseText.isKana($0) || JapaneseText.isKanji($0) }
        }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if let character = characters[safe: selection] {
                    writingPad(for: character)
                } else {
                    ContentUnavailableView("No Japanese characters", systemImage: "pencil.line")
                }
            }
            .padding(16)
        }
        .scrollDisabled(!pending.isEmpty)
        .background(Color.canvas.ignoresSafeArea())
        .navigationTitle("Writing practice")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func writingPad(for character: String) -> some View {
        let reference = StudyReference.glyph(character)?.strokes ?? []
        let drawn = ink[selection] ?? []
        let referenceCount = reference.count == 1 ? "1 reference stroke" : "\(reference.count) reference strokes"
        return VStack(alignment: .leading, spacing: 16) {
            HStack {
                Text(text).font(JojoFont.jp(26, bold: true))
                Spacer()
                Text("\(selection + 1) of \(characters.count)").foregroundStyle(.secondary)
            }
            if characters.count > 1 {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(characters.indices, id: \.self) { index in
                        Button {
                            pending = []
                            selection = index
                        } label: {
                            Text(characters[index]).font(JojoFont.jp(20))
                                .frame(minWidth: 44, minHeight: 44)
                                .background(index == selection ? Color.studyAccent.opacity(0.18) : Color.fieldFill,
                                            in: .rect(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(index == selection ? .isSelected : [])
                    }
                }
            }
            GeometryReader { geometry in
                StrokeGrid(strokes: showGuide ? reference : [], ink: drawn, pending: pending)
                    .contentShape(Rectangle())
                    .highPriorityGesture(DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            pending.append(CGPoint(
                                x: min(1, max(0, value.location.x / max(geometry.size.width, 1))),
                                y: min(1, max(0, value.location.y / max(geometry.size.height, 1)))
                            ))
                        }
                        .onEnded { _ in
                            if !pending.isEmpty { ink[selection, default: []].append(pending) }
                            pending = []
                        })
            }
            .aspectRatio(1, contentMode: .fit)
            .frame(maxWidth: 360)
            .accessibilityLabel("Practice writing \(character)")
            Text(reference.isEmpty ? "\(drawn.count) drawn · Free practice"
                 : "\(drawn.count) drawn · \(referenceCount)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            HStack {
                Button("Undo", systemImage: "arrow.uturn.backward") {
                    ink[selection]?.removeLast()
                }
                .disabled(drawn.isEmpty)
                Spacer()
                Button("Clear", systemImage: "eraser") { ink[selection] = [] }
                    .disabled(drawn.isEmpty)
                if selection + 1 < characters.count {
                    Spacer()
                    Button("Next", systemImage: "arrow.right") { selection += 1 }
                }
            }
            .buttonStyle(.borderless)
            if !reference.isEmpty {
                Toggle("Show stroke guide", isOn: $showGuide)
                DisclosureGroup("Stroke order") { StrokeOrderLesson(strokes: reference) }
            }
        }
    }
}

struct KanaWritingBrowser: View {
    @State private var katakana = false
    private let hiragana = Array(
        "あいうえおかきくけこさしすせそたちつてとなにぬねのはひふへほまみむめもやゆよらりるれろわをん"
        + "がぎぐげござじずぜぞだぢづでどばびぶべぼぱぴぷぺぽゔぁぃぅぇぉゃゅょっゎ"
    )

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                Picker("Kana script", selection: $katakana) {
                    Text("Hiragana").tag(false)
                    Text("Katakana").tag(true)
                }
                .pickerStyle(.segmented)
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 44, maximum: 60), spacing: 8)], spacing: 8) {
                    ForEach(hiragana, id: \.self) { character in
                        let kana = display(character)
                        NavigationLink {
                            WritingPracticeView(text: kana)
                        } label: {
                            Text(kana)
                                .font(JojoFont.jp(21))
                                .foregroundStyle(Color.primary)
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(Color.fieldFill, in: .rect(cornerRadius: 8))
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
            .padding(16)
        }
        .background(Color.canvas.ignoresSafeArea())
        .navigationTitle("Writing practice")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func display(_ character: Character) -> String {
        guard katakana, let first = character.unicodeScalars.first,
              let converted = Unicode.Scalar(first.value + 0x60) else { return String(character) }
        return String(converted)
    }
}
