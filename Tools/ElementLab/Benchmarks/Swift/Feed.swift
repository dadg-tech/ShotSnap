import AppKit

enum Scene: String, CaseIterable {
    case photo, quote, short, long, scroll, navigation, indicator, empty, partial, horizon

    var width: Int {
        switch self {
        case .photo, .navigation, .indicator, .empty: 1206
        case .quote, .long, .partial, .horizon: 1179
        case .short, .scroll: 1290
        }
    }
    var height: Int { [1179: 2556, 1206: 2622, 1290: 2796][width]! }
}

// Design in a 402-point layout. Keep rules one physical pixel tall at every scale.
// Expected edges are layout coordinates, independent of the detector or its result.
@MainActor
final class Feed {
    let scene: Scene
    let dark: Bool
    let g: CGContext
    let scale: CGFloat
    let height: CGFloat
    let bg, ink, gray, rule: Int
    var pixel: CGFloat { 1 / scale }
    var content: [Int]?
    var post: [Int]?

    init(_ scene: Scene, dark: Bool) {
        self.scene = scene
        self.dark = dark
        scale = CGFloat(scene.width) / 402
        height = CGFloat(scene.height) / scale
        (bg, ink, gray, rule) = dark
            ? (0x000000, 0xeff3f4, 0x929ca6, 0x303438)
            : (0xffffff, 0x101419, 0x586673, 0xdce1e5)
        g = bitmap(scene.width, scene.height)
        g.translateBy(x: 0, y: CGFloat(scene.height))
        g.scaleBy(x: scale, y: -scale)
    }

    func snap(_ y: CGFloat) -> CGFloat { (y * scale).rounded() / scale }

    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ rgb: Int, _ r: CGFloat = 0) {
        g.setFillColor(color(rgb).cgColor)
        g.addPath(CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h),
                         cornerWidth: r, cornerHeight: r, transform: nil))
        g.fillPath()
    }

    @discardableResult
    func text(_ s: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ rgb: Int,
              _ weight: NSFont.Weight = .regular) -> CGFloat {
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color(rgb)
        ]
        let string = s as NSString
        string.draw(at: CGPoint(x: x, y: y), withAttributes: attrs)
        return x + string.size(withAttributes: attrs).width
    }

    func icon(_ name: String, _ x: CGFloat, _ y: CGFloat, _ size: CGFloat, _ rgb: Int) {
        let cfg = NSImage.SymbolConfiguration(paletteColors: [color(rgb)])
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)!.withSymbolConfiguration(cfg)!
        let ratio = size / max(image.size.width, image.size.height)
        let w = image.size.width * ratio, h = image.size.height * ratio
        image.draw(in: CGRect(x: x + (size - w) / 2, y: y + (size - h) / 2, width: w, height: h),
                   from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
    }

    func avatar(_ id: Int, _ x: CGFloat, _ y: CGFloat, _ d: CGFloat) {
        let palette = [0x7554e9, 0x146664, 0xeb7644, 0x2576d7, 0x272345]
        let symbols = ["sparkles", "leaf.fill", "sun.max.fill", "paperplane.fill", "moon.stars.fill"]
        box(x, y, d, d, palette[id], d / 2)
        icon(symbols[id], x + d * 0.18, y + d * 0.18, d * 0.64, 0xffffff)
    }

    func byline(_ id: Int, _ y: CGFloat, inset: Bool = false) {
        let names = ["Кира Сокол", "Мира Лесная", "Лев Ветров", "Саша Ким", "Ночной атлас"]
        let details = ["@kira · 4 мин", "@mira · 12 мин", "@lev · 24 мин", "@sasha · 38 мин", "@atlas · 1 ч"]
        avatar(id, inset ? 76 : 12, y, inset ? 21 : 42)
        let end = text(names[id], inset ? 103 : 65, y, inset ? 14 : 16, ink, .bold)
        icon("checkmark.seal.fill", end + 3, y + 1, 16, 0x1d9bf0)
        icon("checkmark", end + 7, y + 5, 8, 0xffffff)
        text(details[id], end + 23, y + 1, inset ? 13 : 14, gray)
        if !inset { icon("ellipsis", 371, y + 2, 17, gray) }
    }

    func lines(_ strings: [String], _ y: CGFloat, inset: Bool = false) {
        for (i, line) in strings.enumerated() {
            text(line, inset ? 76 : 65, y + CGFloat(i * 20), inset ? 15 : 16, ink)
        }
    }

    func reactions(_ bottom: CGFloat, liked: Bool = false) {
        let y = snap(bottom - 30)
        let accent = liked ? 0xf42163 : gray
        icon("bubble.left", 65, y, 18, gray)
        text(liked ? "18" : "6", 86, y + 1, 12, gray)
        icon("arrow.2.squarepath", 126, y, 19, gray)
        text(liked ? "42" : "9", 148, y + 1, 12, gray)
        icon(liked ? "heart.fill" : "heart", 190, y, 18, accent)
        text(liked ? "826" : "103", 211, y + 1, 12, accent)
        for (i, h) in [9, 17, 12, 6].enumerated() {
            box(CGFloat(260 + i * 4), y + CGFloat(17 - h), 2, CGFloat(h), gray)
        }
        text(liked ? "12K" : "3K", 280, y + 1, 12, gray)
        icon("bookmark", 334, y, 17, gray)
        icon("square.and.arrow.up", 368, y - 1, 18, gray)
    }

    func header() {
        text("9:41", 48, 16, 16, ink, .semibold)
        icon("cellularbars", 291, 14, 20, ink)
        icon("wifi", 315, 15, 18, ink)
        icon("battery.100percent", 337, 11, 27, ink)
        avatar(3, 16, 54, 30)
        text("𝕏", 189, 50, 30, ink, .bold)
        icon("slider.horizontal.3", 363, 58, 22, ink)
        text("Для вас", 22, 105, 15, ink, .bold)
        text("Подписки", 122, 105, 15, gray, .semibold)
        text("Дизайн", 238, 105, 15, gray, .semibold)
        text("Код", 338, 105, 15, gray, .semibold)
        box(21, 135, 65, 4, 0x1d9bf0, 2)
        box(0, snap(139), 402, pixel, rule)
    }

    func navigation() {
        let y = height - 78
        g.saveGState()
        let subtle = scene == .navigation
        let shade = color(0).withAlphaComponent(subtle ? 0.05 : 0.17)
        g.setShadow(offset: CGSize(width: 0, height: 3), blur: 15 * scale, color: shade.cgColor)
        let surface = subtle ? (dark ? 0x090b0c : 0xf8fafc) : (dark ? 0x1b1d20 : 0xf6f8fa)
        box(23, y, 356, 59, surface, 30)
        g.restoreGState()
        for (i, name) in ["house.fill", "magnifyingglass", "bell", "envelope"].enumerated() {
            icon(name, CGFloat(58 + 87 * i), y + 17, 25, i == 0 ? ink : gray)
        }
        box(334, y - 68, 50, 50, 0x1d9bf0, 25)
        icon("plus", 347, y - 55, 24, 0xffffff)
        if scene != .navigation { box(141, height - 9, 120, 4, ink, 2) }
    }

    func render() -> CGImage {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: g, flipped: true)
        defer { NSGraphicsContext.restoreGraphicsState() }
        box(0, 0, 402, height, bg)
        header()
        if scene == .empty {
            icon("magnifyingglass", 175, 305, 52, gray)
            text("Здесь пока пусто", 82, 384, 27, ink, .bold)
            text("Попробуйте изменить запрос", 86, 429, 16, gray)
        } else if scene == .partial || scene == .horizon {
            byline(1, 152)
            lines([scene == .partial ? "Плакат из нового выпуска." : "Панорама с северного берега.",
                   "Откройте снимок целиком."], 175)
            artwork(225, height + 150, orbit: scene == .partial)
        } else {
            let top = snap(scene == .short ? 389 : 265)
            byline(0, 152)
            switch scene {
            case .quote: lines(["Поймала себя на том, что выбираю", "книги по шрифту на обложке."], 175)
            case .short: lines(["Мой любимый плакат с выставки", "в старом планетарии."], 175)
            default: lines(["А вы замечали, как меняется", "привычный город на рассвете?"], 175)
            }
            if scene == .short { artwork(221, top - 40, orbit: true) }
            reactions(top)
            box(0, top, 402, pixel, rule)
            let bottom = snap(mainPost(top))
            reactions(bottom, liked: true)
            box(0, bottom, 402, pixel, rule)
            let first = Int((top * scale).rounded()) + 1
            content = [first, Int(((bottom - 34) * scale).rounded())]
            post = [first, Int((bottom * scale).rounded())]
            byline(2, bottom + 13)
            if scene == .photo {
                lines(["Сегодня открываем выставку", "плакатов. Заглядывайте к нам!"], bottom + 36)
            } else {
                lines(["Разобрал старую плёнку. Вот", "что нашлось на последнем кадре."], bottom + 36)
            }
            artwork(bottom + 83, bottom + 301, orbit: scene == .photo)
            if scene == .scroll { box(399, top - 50, 3, 153, 0x919aa4, 1.5) }
        }
        if scene != .partial && scene != .horizon { navigation() }
        return g.makeImage()!
    }

    private func mainPost(_ top: CGFloat) -> CGFloat {
        switch scene {
        case .long:
            byline(3, top + 13)
            lines(["Вчера шёл домой и зарисовывал", "все вывески по пути. За полчаса", "насчитал семь разных начертаний", "одной буквы «Ж» и ни одной", "похожей пары.", "", "Теперь хочу собрать из этих букв", "целый городской алфавит.", "Сегодня иду искать «Щ»."], top + 36)
            return top + 265
        case .short:
            byline(1, top + 13)
            lines(["Самое тихое время в городе —", "пять минут до первого трамвая."], top + 36)
            return top + 126
        case .quote:
            byline(3, top + 13)
            lines(["Наконец-то можно показать,", "над чем мы работали всю осень."], top + 36)
            let y = snap(top + 85)
            let end = snap(y + 257)
            box(65, y, 325, end - y, rule, 15)
            box(65 + pixel, y + pixel, 325 - 2 * pixel, end - y - 2 * pixel, bg, 15)
            byline(4, y + 11, inset: true)
            lines(["Новая серия плакатов о движении", "планет. Первый выпуск уже здесь."], y + 39, inset: true)
            artwork(y + 88, end - 10, orbit: true, x: 76, w: 303)
            return end + 40
        case .photo, .scroll, .navigation, .indicator:
            byline(1, top + 13)
            lines(["Первый свет на озере. До выхода", "из бухты оставалось десять минут."], top + 36)
            let bottom = snap(scene == .navigation || scene == .indicator ? height - 75 : top + 367)
            artwork(top + 85, bottom - 40, orbit: false)
            return bottom
        default: preconditionFailure("Not a full post")
        }
    }
}
