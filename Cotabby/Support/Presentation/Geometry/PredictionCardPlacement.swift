import CoreGraphics
import Foundation

enum PredictionCardPlacement {
    static func usesCandidateAvoidance(bundleIdentifier: String?, urlString: String?) -> Bool {
        switch bundleIdentifier?.lowercased() {
        case "com.microsoft.word", "com.bytedance.macos.feishu", "com.bytedance.macos.lark", "com.electron.lark":
            return true
        default:
            break
        }
        guard let urlString, let host = URL(string: urlString)?.host?.lowercased() else {
            return false
        }
        return ["feishu.cn", "larksuite.com", "larkoffice.com"].contains {
            host == $0 || host.hasSuffix("." + $0)
        }
    }

    static func avoidCandidates(
        card: CGRect, caret: CGRect, screen: CGRect, candidates: [CGRect]
    ) -> CGRect {
        let safe = screen.insetBy(dx: 8, dy: 8)
        let obstacles = candidates.map { $0.insetBy(dx: -8, dy: -8) } + [caret.insetBy(dx: -4, dy: -4)]
        let lineGap: CGFloat = 18
        // The candidate list can open after the card or be absent from WindowServer metadata.
        let reservedBelow = CGRect(x: caret.minX - 24, y: caret.minY - 90, width: 440, height: 90)
        let avoid = obstacles + [reservedBelow]
        var origins = [CGPoint(x: card.minX, y: caret.maxY + lineGap)]
        for obstacle in avoid {
            origins.append(CGPoint(x: card.minX, y: obstacle.maxY + 1))
            origins.append(CGPoint(x: obstacle.maxX + 1, y: caret.midY - card.height / 2))
            origins.append(CGPoint(x: obstacle.minX - card.width - 1, y: caret.midY - card.height / 2))
            origins.append(CGPoint(x: card.minX, y: obstacle.minY - card.height - 1))
        }
        origins.append(card.origin)
        let frames = origins.map { origin in
            CGRect(
                x: max(safe.minX, min(origin.x, safe.maxX - card.width)),
                y: max(safe.minY, min(origin.y, safe.maxY - card.height)),
                width: card.width, height: card.height
            )
        }
        if let frame = frames.first(where: { frame in
            !avoid.contains { frame.intersects($0) }
        }) {
            return frame
        }
        func coveredArea(_ frame: CGRect) -> CGFloat {
            obstacles.reduce(0) { total, obstacle in
                let overlap = frame.intersection(obstacle)
                return overlap.isNull ? total : total + overlap.width * overlap.height
            }
        }
        return frames.min { coveredArea($0) < coveredArea($1) } ?? card
    }
}
