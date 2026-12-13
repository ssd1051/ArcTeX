import Foundation

enum CropHandle: CaseIterable {
    case topLeft, topRight, bottomLeft, bottomRight, top, bottom, left, right, move, draw

    static let edges = allCases.filter { $0 != .move && $0 != .draw }

    var west: Bool { self == .topLeft || self == .bottomLeft || self == .left }
    var east: Bool { self == .topRight || self == .bottomRight || self == .right }
    var north: Bool { self == .topLeft || self == .topRight || self == .top }
    var south: Bool { self == .bottomLeft || self == .bottomRight || self == .bottom }

    func anchor(in box: CGRect) -> CGPoint {
        CGPoint(x: west ? box.minX : east ? box.maxX : box.midX,
                y: north ? box.minY : south ? box.maxY : box.midY)
    }
}

/// All interaction happens in flipped view points. Convert to slide-relative
/// coordinates only once per event, always from the original drag anchor.
struct CropLayout {
    let page: CGRect
    let crop: SlideCrop

    var box: CGRect {
        let r = crop.rect
        return CGRect(x: page.minX + r.minX * page.width, y: page.minY + r.minY * page.height,
                      width: r.width * page.width, height: r.height * page.height)
    }

    func zone(_ handle: CropHandle) -> CGRect {
        let r = box
        let radiusX = min(8, r.width * 0.27)
        let radiusY = min(8, r.height * 0.27)
        let anchor = handle.anchor(in: r)
        let dx = handle.west || handle.east ? radiusX : max(1, r.width / 2 - radiusX)
        let dy = handle.north || handle.south ? radiusY : max(1, r.height / 2 - radiusY)
        return CGRect(x: anchor.x - dx, y: anchor.y - dy, width: dx * 2, height: dy * 2)
    }

    func handle(at point: CGPoint) -> CropHandle? {
        guard !page.isEmpty else { return nil }
        if let edge = CropHandle.edges.first(where: { zone($0).contains(point) }) { return edge }
        if box.contains(point) { return .move }
        return page.contains(point) ? .draw : nil
    }
}

struct CropDrag {
    private let layout: CropLayout
    private let start: CGPoint
    let handle: CropHandle

    init?(layout: CropLayout, start: CGPoint) {
        guard let hit = layout.handle(at: start) else { return nil }
        self.layout = layout
        self.start = start
        handle = hit
    }

    func result(at point: CGPoint) -> SlideCrop {
        let page = layout.page
        let box = layout.box
        let dx = point.x - start.x
        let dy = point.y - start.y
        guard dx.isFinite, dy.isFinite else { return layout.crop }
        let result: CGRect
        switch handle {
        case .draw:
            let x = min(page.maxX, max(page.minX, point.x))
            let y = min(page.maxY, max(page.minY, point.y))
            guard abs(x - start.x) >= 3, abs(y - start.y) >= 3 else { return layout.crop }
            result = CGRect(x: min(start.x, x), y: min(start.y, y), width: abs(x - start.x), height: abs(y - start.y))
        case .move:
            let tx = min(page.maxX - box.maxX, max(page.minX - box.minX, dx))
            let ty = min(page.maxY - box.maxY, max(page.minY - box.minY, dy))
            result = box.offsetBy(dx: tx, dy: ty)
        default:
            result = resized(dx: dx, dy: dy)
        }
        let x = max(0, (result.minX - page.minX) / page.width)
        let y = max(0, (result.minY - page.minY) / page.height)
        let rect = CGRect(x: x, y: y, width: min(1 - x, result.width / page.width),
                          height: min(1 - y, result.height / page.height))
        return (try? SlideCrop(rect)) ?? layout.crop
    }

    private func resized(dx: CGFloat, dy: CGFloat) -> CGRect {
        let page = layout.page
        let box = layout.box
        let w = min(8, box.width)
        let h = min(8, box.height)
        let x0 = handle.west ? min(box.maxX - w, max(page.minX, box.minX + dx)) : box.minX
        let x1 = handle.east ? max(box.minX + w, min(page.maxX, box.maxX + dx)) : box.maxX
        let y0 = handle.north ? min(box.maxY - h, max(page.minY, box.minY + dy)) : box.minY
        let y1 = handle.south ? max(box.minY + h, min(page.maxY, box.maxY + dy)) : box.maxY
        return CGRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}
