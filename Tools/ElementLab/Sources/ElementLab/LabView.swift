import SwiftUI
import ElementDetection

private extension Candidate.Kind {
    var title: String {
        switch self {
        case .content: "Без реакций"
        case .post: "Весь пост"
        case .screenshot: "Весь снимок"
        case .paragraph: "Текст"
        case .manual: "Своя область"
        case .attachment: "Вложение"
        case .photo: "Изображение"
        }
    }
}

struct LabView: View {
    let lab: Lab
    @State private var showBoxes = false
    @GestureState private var drag: CGRect?

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button("Открыть…", systemImage: "folder", action: lab.choose).keyboardShortcut("o")
                Text(lab.name).lineLimit(1).truncationMode(.middle)
                Spacer()
                if lab.detection != nil {
                    Toggle("Контуры", isOn: $showBoxes).toggleStyle(.switch).controlSize(.small)
                }
                if lab.urls.count > 1 {
                    Divider().frame(height: 18)
                    Button("Назад", systemImage: "chevron.left") { lab.load(lab.index - 1) }
                        .labelStyle(.iconOnly).disabled(lab.index == 0).keyboardShortcut(.leftArrow, modifiers: [])
                    Text("\(lab.index + 1) / \(lab.urls.count)").monospacedDigit()
                    Button("Вперёд", systemImage: "chevron.right") { lab.load(lab.index + 1) }
                        .labelStyle(.iconOnly).disabled(lab.index + 1 == lab.urls.count)
                        .keyboardShortcut(.rightArrow, modifiers: [])
                }
            }.padding(14)
            Divider()
            HStack(spacing: 0) {
                ZStack {
                    Color.black.opacity(0.86)
                    if let image = lab.image {
                        GeometryReader { geo in
                            let scale = min(geo.size.width / CGFloat(image.width), geo.size.height / CGFloat(image.height))
                            canvas(image: image, scale: scale)
                                .frame(width: CGFloat(image.width) * scale, height: CGFloat(image.height) * scale)
                                .position(x: geo.size.width / 2, y: geo.size.height / 2)
                        }.padding(16)
                    } else {
                        Text(lab.message.isEmpty ? "Откройте один или несколько снимков" : lab.message)
                            .foregroundStyle(.white)
                    }
                }
                Divider()
                inspector.frame(minWidth: 310, idealWidth: 380, maxWidth: 420)
            }
        }
    }

    private func canvas(image: CGImage, scale: CGFloat) -> some View {
        Image(decorative: image, scale: 1).resizable()
            .overlay {
                Canvas { context, size in
                    let transform = CGAffineTransform(scaleX: scale, y: scale)
                    if showBoxes, let elements = lab.detection?.elements {
                        for element in elements {
                            context.stroke(Path(element.rect.applying(transform)), with: .color(.orange.opacity(0.72)), lineWidth: 1)
                        }
                    }
                    guard let frame = drag ?? lab.selected?.rect.applying(transform) else { return }
                    var mask = Path(CGRect(origin: .zero, size: size))
                    mask.addRect(frame)
                    context.fill(mask, with: .color(.black.opacity(0.56)), style: .init(eoFill: true))
                    context.stroke(Path(frame), with: .color(.mint), lineWidth: 2)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).updating($drag) { value, state, _ in
                state = CGRect(origin: value.startLocation, size: value.translation).standardized
            }.onEnded { value in
                let box = CGRect(origin: value.startLocation, size: value.translation).standardized
                if box.width < 4 || box.height < 4 {
                    lab.select(CGPoint(x: value.startLocation.x / scale, y: value.startLocation.y / scale))
                } else {
                    lab.draw(box.applying(.init(scaleX: 1 / scale, y: 1 / scale)))
                }
            })
    }

    private var inspector: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Результат").font(.title2.bold())
            if let crop = lab.crop, let detection = lab.detection {
                Image(decorative: crop, scale: 1).resizable().scaledToFit()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                HStack {
                    Text("\(crop.width) × \(crop.height) px").monospacedDigit()
                    Spacer()
                    Text("\(lab.elapsed) мс").foregroundStyle(.secondary)
                }
                if !detection.textAvailable { Text("Vision недоступен").foregroundStyle(.secondary) }
                Divider()
                ForEach(Array(lab.path.enumerated()), id: \.offset) { i, item in
                    Button {
                        lab.setLevel(i)
                    } label: {
                        HStack {
                            Image(systemName: i == lab.level ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(i == lab.level ? Color.accentColor : .secondary)
                            Text(item.kind.title)
                            Spacer()
                            Text("\(Int(item.rect.width)) × \(Int(item.rect.height))")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                        }.contentShape(Rectangle())
                    }.buttonStyle(.plain)
                }
                HStack {
                    Button("Шире") { lab.setLevel(lab.level - 1) }.disabled(lab.level == 0)
                        .keyboardShortcut(.upArrow, modifiers: [])
                    Button("Уже") { lab.setLevel(lab.level + 1) }.disabled(lab.level + 1 >= lab.path.count)
                        .keyboardShortcut(.downArrow, modifiers: [])
                    Spacer()
                    Text(lab.message).foregroundStyle(.secondary)
                }
            } else { Spacer() }
            Text("Кликните по элементу или протяните рамку вручную. ↑ и ↓ меняют уровень выделения.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Сохранить PNG…", action: lab.save).keyboardShortcut("s")
                Spacer()
                Button("Скопировать", action: lab.copy).buttonStyle(.borderedProminent).keyboardShortcut("c")
            }.controlSize(.large).disabled(lab.selected == nil)
        }.padding(20)
    }
}
