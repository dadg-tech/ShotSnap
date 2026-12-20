import ApplicationServices
import Foundation

/// All coordinates here are global Quartz points. Never read text or values.
struct ElementPath: Sendable {
    struct Node {
        let role: String
        var frame: CGRect?
        var subrole: String? = nil
        var children: Int? = nil
        var galleryID: UUID?
        var mediaWrapper = false
        var verifiedArticleBounds = false
        var mixedChildren: Bool? = nil
        var peerWidth: Bool? = nil

        var article: Bool { subrole == "AXDocumentArticle" || role == "AXArticle" }
        var viewport: Bool { ["AXScrollArea", "AXWebArea", "AXWindow"].contains(role) }
    }

    let depths: [Int]
    var selectedDepth: Int? { depths.indices.contains(index) ? depths[index] : nil }
    let frames: [CGRect]
    let onlyContainer: Bool
    private let galleryID: UUID?
    private let imageIndex: Int?
    private var crossingGalleryGap = false
    private(set) var index = 0
    private(set) var manual = false
    let smartDepth: Int?
    var selected: CGRect? { frames.indices.contains(index) ? frames[index] : nil }

    init(nodes: [Node] = [], point: CGPoint = .zero, bounds: CGRect = .zero) {
        var clip = bounds
        for node in nodes where node.viewport {
            if let frame = node.frame, frame.contains(point) { clip = clip.intersection(frame) }
        }
        let selection = ElementRanking(nodes: nodes, point: point, clip: clip)
        let gallery = nodes.firstIndex { $0.galleryID != nil }
        galleryID = gallery.flatMap { nodes[$0].galleryID }
        imageIndex = gallery.flatMap { group in
            selection.levels.firstIndex { $0.depth < group && nodes[$0.depth].role == "AXImage" }
        }
        depths = selection.levels.map(\.depth)
        frames = selection.levels.map(\.rect)
        smartDepth = selection.smartDepth
        onlyContainer = frames.count == 1 && frames.first == clip
    }

    func choosingSmart() -> ElementPath {
        var updated = self
        if let smartDepth, let position = depths.firstIndex(of: smartDepth) {
            updated.index = position
        }
        return updated
    }

    /// A different child can be under the pointer while the selected parent stays put.
    func preservingParent(from previous: ElementPath) -> ElementPath {
        var updated = self
        if previous.crossingGalleryGap || (previous.manual && previous.imageIndex == previous.index) {
            guard let galleryID, galleryID == previous.galleryID else { return self }
            guard let imageIndex else {
                // A narrow gutter can produce a hit between two images.
                updated.crossingGalleryGap = true
                return updated
            }
            updated.index = imageIndex
        } else {
            guard previous.manual, let selected = previous.selected,
                  let newIndex = frames.firstIndex(of: selected) else { return self }
            updated.index = newIndex
        }
        updated.manual = true
        return updated
    }

    mutating func move(by step: Int) {
        guard frames.indices.contains(index + step) else { return }
        crossingGalleryGap = false
        index += step
        manual = true
    }
}

/// Serialize cross-process AX calls away from the UI and the keyboard event tap.
actor ElementPicker {
    func pick(pid: pid_t, point: CGPoint, bounds: CGRect) -> ElementPath {
        let app = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(app, 0.15)
        var current: AXUIElement?
        guard AXUIElementCopyElementAtPosition(app, Float(point.x), Float(point.y), &current) == .success
        else { return ElementPath() }

        var nodes = [ElementPath.Node]()
        var elements = [AXUIElement]()
        while let element = current, nodes.count < 40, !Task.isCancelled {
            AXUIElementSetMessagingTimeout(element, 0.15)
            let keys = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXParentAttribute, kAXSubroleAttribute]
            var output: CFArray?
            guard AXUIElementCopyMultipleAttributeValues(element, keys as CFArray, [], &output) == .success,
                  let values = output as? [AnyObject], values.count == keys.count else { break }
            let role = values[0] as? String ?? ""
            if role == kAXApplicationRole { break }
            var origin = CGPoint.zero
            var size = CGSize.zero
            var frame: CGRect?
            if CFGetTypeID(values[1]) == AXValueGetTypeID(),
               CFGetTypeID(values[2]) == AXValueGetTypeID(),
               AXValueGetValue(values[1] as! AXValue, .cgPoint, &origin),
               AXValueGetValue(values[2] as! AXValue, .cgSize, &size),
               origin.x.isFinite, origin.y.isFinite, size.width.isFinite, size.height.isFinite,
               size.width > 0, size.height > 0 {
                frame = CGRect(origin: origin, size: size)
            }
            let subrole = values[4] as? String
            var count = 0
            let known = AXUIElementGetAttributeValueCount(element, kAXChildrenAttribute as CFString, &count) == .success
            elements.append(element)
            nodes.append(.init(role: role, frame: frame, subrole: subrole, children: known ? count : nil))
            guard role != kAXWindowRole, CFGetTypeID(values[3]) == AXUIElementGetTypeID() else { break }
            current = (values[3] as! AXUIElement)
        }
        if nodes.contains(where: \.article) {
            correctArticleBounds(&nodes, elements: elements, point: point)
        } else {
            // Bound fallback sampling on busy pages.
            let deadline = ContinuousClock.now.advanced(by: .milliseconds(22))
            var sampled = 0
            for i in nodes.indices {
                guard sampled < 3, !Task.isCancelled, ContinuousClock.now < deadline else { break }
                guard ["AXGroup", "AXCell", "AXRow"].contains(nodes[i].role),
                      nodes[i].subrole?.hasPrefix("AXLandmark") != true,
                      let rect = nodes[i].frame, rect.contains(point), rect.width >= 180,
                      rect.height >= 54, rect.height <= bounds.height * 2,
                      (2...30).contains(nodes[i].children ?? 0) else { continue }
                sampled += 1
                let children = sample(elements[i], deadline: deadline)
                nodes[i].mixedChildren = Set(children.map { $0.role }.filter { !$0.isEmpty }).count > 1
                if i + 1 < nodes.count, (nodes[i + 1].children ?? 0) >= 2 {
                    let siblings = sample(elements[i + 1], deadline: deadline)
                    nodes[i].peerWidth = siblings.contains {
                        !CFEqual(elements[i], $0.element) && $0.role == nodes[i].role &&
                        abs($0.size.width - rect.width) <= rect.width * 0.08 && $0.size.height >= 54
                    }
                }
            }
        }
        identifyGallery(&nodes, elements: elements, point: point)
        return ElementPath(nodes: nodes, point: point, bounds: bounds).choosingSmart()
    }

    // Keep AX objects on the picker actor. Only the transient identity crosses
    // to the overlay, and two galleries at the same position remain distinct.
    private var lastGallery: (element: AXUIElement, id: UUID)?

    private func identifyGallery(_ nodes: inout [ElementPath.Node], elements: [AXUIElement], point: CGPoint) {
        guard let article = nodes.firstIndex(where: { $0.article }),
              let group = nodes[..<article].firstIndex(where: {
                  $0.role == "AXTabGroup" && ($0.children ?? 0) >= 2 && $0.frame?.contains(point) == true
              }) else { return }
        if let lastGallery, CFEqual(lastGallery.element, elements[group]) {
            nodes[group].galleryID = lastGallery.id
        } else {
            let id = UUID()
            lastGallery = (elements[group], id)
            nodes[group].galleryID = id
        }
    }

    private func sample(_ parent: AXUIElement, deadline: ContinuousClock.Instant)
        -> [(element: AXUIElement, role: String, size: CGSize)] {
        guard !Task.isCancelled, ContinuousClock.now < deadline else { return [] }
        AXUIElementSetMessagingTimeout(parent, 0.012)
        var output: CFArray?
        guard AXUIElementCopyAttributeValues(parent, kAXChildrenAttribute as CFString, 0, 5, &output) == .success,
              let children = output as? [AnyObject] else { return [] }
        var result = [(AXUIElement, String, CGSize)]()
        for object in children where CFGetTypeID(object) == AXUIElementGetTypeID() {
            guard !Task.isCancelled, ContinuousClock.now < deadline else { break }
            let child = object as! AXUIElement
            AXUIElementSetMessagingTimeout(child, 0.012)
            var values: CFArray?
            let keys = [kAXRoleAttribute, kAXSizeAttribute] as CFArray
            guard AXUIElementCopyMultipleAttributeValues(child, keys, [], &values) == .success,
                  let pair = values as? [AnyObject], pair.count == 2, let role = pair[0] as? String else { continue }
            var size = CGSize.zero
            if CFGetTypeID(pair[1]) == AXValueGetTypeID() {
                _ = AXValueGetValue(pair[1] as! AXValue, .cgSize, &size)
            }
            result.append((child, role, size))
        }
        return result
    }
}

/// A mouse detent is one step. Accumulate precise trackpad deltas and discard inertia.
struct ElementScroll {
    private var distance: CGFloat = 0
    private var lastTime: TimeInterval = -.infinity
    private var lastStep: TimeInterval = -.infinity

    mutating func step(delta: CGFloat, precise: Bool, time: TimeInterval) -> Int? {
        guard delta != 0 else { return nil }
        let direction = delta > 0 ? 1 : -1
        guard precise else { return direction }
        if time - lastTime > 0.25 || delta * distance < 0 { distance = 0 }
        lastTime = time
        guard time - lastStep >= 0.14 else { return nil }
        distance += delta
        guard abs(distance) >= 24 else { return nil }
        distance = 0
        lastStep = time
        return direction
    }
}
