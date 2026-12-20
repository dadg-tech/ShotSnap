import ApplicationServices
import Foundation

/// All coordinates here are global Quartz points. Never read text or values.
struct ElementPath: Sendable {
    struct Node {
        let role: String
        let frame: CGRect?
    }

    let frames: [CGRect]
    let onlyContainer: Bool
    private(set) var index = 0
    private var holdingParent = false
    var selected: CGRect? { frames.indices.contains(index) ? frames[index] : nil }

    init(nodes: [Node] = [], point: CGPoint = .zero, bounds: CGRect = .zero) {
        var clip = bounds
        for node in nodes where ["AXScrollArea", "AXWebArea", "AXWindow"].contains(node.role) {
            if let frame = node.frame, frame.contains(point) { clip = clip.intersection(frame) }
        }
        var result = [CGRect]()
        for node in nodes {
            guard let frame = node.frame else { continue }
            let visible = frame.intersection(clip)
            guard visible.contains(point), visible.width >= 4, visible.height >= 4,
                  !result.contains(visible) else { continue }
            result.append(visible)
        }
        frames = result
        onlyContainer = result.count == 1 && result.first == clip
    }

    /// A different child can be under the pointer while the selected parent stays put.
    func preservingParent(from previous: ElementPath) -> ElementPath {
        guard previous.holdingParent, let selected = previous.selected,
              let newIndex = frames.firstIndex(of: selected) else { return self }
        var updated = self
        updated.index = newIndex
        updated.holdingParent = true
        return updated
    }

    mutating func move(by step: Int) {
        guard frames.indices.contains(index + step) else { return }
        index += step
        holdingParent = index > 0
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
        while let element = current, nodes.count < 40, !Task.isCancelled {
            AXUIElementSetMessagingTimeout(element, 0.15)
            let keys = [kAXRoleAttribute, kAXPositionAttribute, kAXSizeAttribute, kAXParentAttribute]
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
            nodes.append(.init(role: role, frame: frame))
            guard role != kAXWindowRole, CFGetTypeID(values[3]) == AXUIElementGetTypeID() else { break }
            current = (values[3] as! AXUIElement)
        }
        return ElementPath(nodes: nodes, point: point, bounds: bounds)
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
