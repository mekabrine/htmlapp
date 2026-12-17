import SwiftUI

/// A small isometric slab of voxels that reacts to what Forge is doing to
/// the source, using the familiar diff colors: green voxels drop in for added
/// lines, red voxels split off and fly away for removed lines, and yellow
/// voxels flash for edited lines. While bytes stream in without line changes,
/// tops shimmer; while Forge waits on the AI, the slab breathes slowly.
struct ForgeVoxelView: View {
    let pulse: ForgeEditPulse
    let active: Bool

    @State private var field = ForgeVoxelField()
    @Environment(\.colorScheme) private var colorScheme
    private let tick = Timer.publish(every: 0.07, on: .main, in: .common).autoconnect()

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active)) { context in
            Canvas { canvas, size in
                field.draw(in: &canvas, size: size, now: context.date,
                           dark: colorScheme == .dark,
                           waiting: isWaiting(at: context.date))
            }
        }
        .onAppear { field.sync(to: pulse, seedOnly: true) }
        .onChange(of: pulse) { field.sync(to: $0, seedOnly: false) }
        .onReceive(tick) { date in
            guard active else { return }
            field.step(at: date, streaming: isStreaming(at: date))
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Forge activity: \(pulse.added) lines added, \(pulse.removed) removed, \(pulse.changed) edited")
    }

    private func isStreaming(at date: Date) -> Bool {
        guard let last = pulse.lastDataAt else { return false }
        return date.timeIntervalSince(last) < 1.5
    }

    private func isWaiting(at date: Date) -> Bool {
        active && !isStreaming(at: date)
    }
}

/// Mutable voxel state. Not observed by SwiftUI: the TimelineView redraws the
/// Canvas every frame, and events are fed in from onChange and a timer.
final class ForgeVoxelField {
    static let side = 8
    static let maxHeight = 4

    private struct Mark { let kind: ForgeEditPulse.Kind; let start: Date }
    private struct Particle { let column: Int; let level: Int; let start: Date; let dx: Double; let dy: Double }

    private var heights = Array(repeating: 1, count: side * side)
    private var marks: [Int: Mark] = [:]          // key: column * 16 + level
    private var drops: [Int: Date] = [:]          // key: column * 16 + level
    private var shimmer: [Int: Date] = [:]        // key: column
    private var particles: [Particle] = []
    private var queue: [ForgeEditPulse.Kind] = []
    private var seen = (added: 0, removed: 0, changed: 0)
    private var lastShimmer = Date.distantPast
    private var generator = SystemRandomNumberGenerator()

    // MARK: Events

    func sync(to pulse: ForgeEditPulse, seedOnly: Bool) {
        // A new run resets counts; start counting from there.
        if pulse.added < seen.added || pulse.removed < seen.removed || pulse.changed < seen.changed || seedOnly {
            seen = (pulse.added, pulse.removed, pulse.changed)
            if seedOnly { return }
        }
        let added = pulse.added - seen.added
        let removed = pulse.removed - seen.removed
        let changed = pulse.changed - seen.changed
        seen = (pulse.added, pulse.removed, pulse.changed)
        enqueue(added: added, removed: removed, changed: changed)
    }

    /// Spreads a burst over time. Large diffs are scaled down so the slab
    /// stays readable: a handful of voxels per kind, in proportion.
    private func enqueue(added: Int, removed: Int, changed: Int) {
        let total = added + removed + changed
        guard total > 0 else { return }
        let budget = min(total, 24)
        func share(_ n: Int) -> Int { n == 0 ? 0 : max(1, Int((Double(n) / Double(total) * Double(budget)).rounded())) }
        var batch: [ForgeEditPulse.Kind] = []
        batch += Array(repeating: .added, count: share(added))
        batch += Array(repeating: .removed, count: share(removed))
        batch += Array(repeating: .changed, count: share(changed))
        batch.shuffle(using: &generator)
        queue.append(contentsOf: batch)
        if queue.count > 48 { queue.removeFirst(queue.count - 48) }
    }

    func step(at now: Date, streaming: Bool) {
        let perTick = queue.count > 16 ? 3 : (queue.count > 6 ? 2 : 1)
        for _ in 0..<perTick where !queue.isEmpty {
            apply(queue.removeFirst(), at: now)
        }
        if queue.isEmpty, streaming, now.timeIntervalSince(lastShimmer) > 0.35 {
            shimmer[Int.random(in: 0..<heights.count, using: &generator)] = now
            lastShimmer = now
        }
        // Housekeeping.
        marks = marks.filter { now.timeIntervalSince($0.value.start) < 1.6 }
        drops = drops.filter { now.timeIntervalSince($0.value) < 0.6 }
        shimmer = shimmer.filter { now.timeIntervalSince($0.value) < 0.8 }
        particles.removeAll { now.timeIntervalSince($0.start) > 0.9 }
    }

    private func apply(_ kind: ForgeEditPulse.Kind, at now: Date) {
        switch kind {
        case .added:
            let minHeight = heights.min() ?? 0
            if minHeight >= Self.maxHeight {
                // Full slab: show the addition as a green flash on top.
                let column = Int.random(in: 0..<heights.count, using: &generator)
                marks[column * 16 + heights[column] - 1] = Mark(kind: .added, start: now)
                return
            }
            // Prefer low columns so the slab fills evenly.
            let candidates = heights.indices.filter { heights[$0] <= minHeight + 1 && heights[$0] < Self.maxHeight }
            guard let column = candidates.randomElement(using: &generator) else { return }
            let level = heights[column]
            heights[column] += 1
            marks[column * 16 + level] = Mark(kind: .added, start: now)
            drops[column * 16 + level] = now
        case .removed:
            let maxHeight = heights.max() ?? 0
            guard maxHeight > 0 else { return }
            let candidates = heights.indices.filter { heights[$0] >= max(1, maxHeight - 1) }
            guard let column = candidates.randomElement(using: &generator) else { return }
            let level = heights[column] - 1
            heights[column] -= 1
            marks[column * 16 + level] = nil
            let (row, col) = (column / Self.side, column % Self.side)
            let center = Double(Self.side - 1) / 2
            var dx = Double(col) - center, dy = Double(row) - center
            let length = max(0.5, (dx * dx + dy * dy).squareRoot())
            dx /= length; dy /= length
            particles.append(Particle(column: column, level: level, start: now, dx: dx, dy: dy))
            // Keep the slab from emptying out on big deletions.
            if heights.reduce(0, +) < Self.side * Self.side / 2,
               let low = heights.indices.min(by: { heights[$0] < heights[$1] }) {
                heights[low] += 1
            }
        case .changed:
            let column = Int.random(in: 0..<heights.count, using: &generator)
            guard heights[column] > 0 else { return }
            marks[column * 16 + heights[column] - 1] = Mark(kind: .changed, start: now)
        }
    }

    // MARK: Drawing

    private typealias RGB = (r: Double, g: Double, b: Double)
    private static let green: RGB = (0.18, 0.64, 0.31)    // GitHub additions
    private static let red: RGB = (0.81, 0.13, 0.18)      // GitHub deletions
    private static let yellow: RGB = (0.83, 0.65, 0.17)   // GitHub modified

    func draw(in canvas: inout GraphicsContext, size: CGSize, now: Date, dark: Bool, waiting: Bool) {
        let n = Double(Self.side)
        // Tile size so the slab plus the tallest possible stack fits, centered.
        let tile = min(size.width / (n + 0.5), size.height / (n * 0.5 + Double(Self.maxHeight) * 0.55 + 0.4))
        let halfW = tile / 2, halfH = tile / 4, voxelH = tile * 0.55
        let totalHeight = n * 2 * halfH + Double(Self.maxHeight) * voxelH
        let baseY = (size.height - totalHeight) / 2 + halfH + Double(Self.maxHeight - 1) * voxelH
        let reduceMotion = HTMLAppMotion.reduceMotion
        let breathe = waiting && !reduceMotion ? sin(now.timeIntervalSinceReferenceDate * 1.6) * tile * 0.06 : 0
        let base: RGB = dark ? (0.42, 0.43, 0.46) : (0.80, 0.81, 0.84)

        func position(row: Int, col: Int, level: Double) -> CGPoint {
            CGPoint(x: size.width / 2 + Double(col - row) * halfW,
                    y: baseY + Double(col + row) * halfH - level * voxelH + breathe)
        }

        func tint(for key: Int, column: Int) -> (RGB, Double) {
            var color = base
            var glow = 0.0
            if let mark = marks[key] {
                let t = now.timeIntervalSince(mark.start)
                let strength = max(0, 1 - t / 1.6)
                let target: RGB = mark.kind == .added ? Self.green : (mark.kind == .removed ? Self.red : Self.yellow)
                color = mix(base, target, strength)
            }
            if let lit = shimmer[column] {
                glow = max(0, 1 - now.timeIntervalSince(lit) / 0.8) * 0.18
            }
            return (color, glow)
        }

        // Back-to-front: rows and columns by depth, then upward.
        for depth in 0..<(Self.side * 2 - 1) {
            for row in 0..<Self.side {
                let col = depth - row
                guard col >= 0, col < Self.side else { continue }
                let column = row * Self.side + col
                for level in 0..<heights[column] {
                    let key = column * 16 + level
                    var lift = 0.0
                    var alpha = 1.0
                    if let dropStart = drops[key], !reduceMotion {
                        let t = min(1, now.timeIntervalSince(dropStart) / 0.45)
                        lift = (1 - easeOutBack(t)) * 2.2
                        alpha = min(1, t * 2)
                    }
                    let (color, glow) = level == heights[column] - 1 ? tint(for: key, column: column) : tint(for: key, column: -1)
                    drawVoxel(in: &canvas, at: position(row: row, col: col, level: Double(level) + lift),
                              halfW: halfW, halfH: halfH, height: voxelH, color: color, glow: glow, alpha: alpha)
                }
            }
        }

        // Removed voxels split off, drift outward and up, and fade.
        for particle in particles {
            let t = now.timeIntervalSince(particle.start) / 0.9
            guard t >= 0, t <= 1 else { continue }
            let row = particle.column / Self.side, col = particle.column % Self.side
            var point = position(row: row, col: col, level: Double(particle.level))
            if !reduceMotion {
                let travel = easeOut(t) * tile * 1.6
                point.x += (particle.dx - particle.dy) * travel * 0.7
                point.y += (particle.dx + particle.dy) * travel * 0.35 - easeOut(t) * tile * 1.1
            }
            let scale = reduceMotion ? 1 : 1 - t * 0.45
            drawVoxel(in: &canvas, at: point, halfW: halfW * scale, halfH: halfH * scale,
                      height: voxelH * scale, color: Self.red, glow: 0, alpha: 1 - t)
        }
    }

    private func drawVoxel(in canvas: inout GraphicsContext, at top: CGPoint, halfW: Double, halfH: Double,
                           height: Double, color: RGB, glow: Double, alpha: Double) {
        guard alpha > 0.01 else { return }
        let t = top
        var topFace = Path()
        topFace.move(to: CGPoint(x: t.x, y: t.y - halfH))
        topFace.addLine(to: CGPoint(x: t.x + halfW, y: t.y))
        topFace.addLine(to: CGPoint(x: t.x, y: t.y + halfH))
        topFace.addLine(to: CGPoint(x: t.x - halfW, y: t.y))
        topFace.closeSubpath()

        var left = Path()
        left.move(to: CGPoint(x: t.x - halfW, y: t.y))
        left.addLine(to: CGPoint(x: t.x, y: t.y + halfH))
        left.addLine(to: CGPoint(x: t.x, y: t.y + halfH + height))
        left.addLine(to: CGPoint(x: t.x - halfW, y: t.y + height))
        left.closeSubpath()

        var right = Path()
        right.move(to: CGPoint(x: t.x + halfW, y: t.y))
        right.addLine(to: CGPoint(x: t.x, y: t.y + halfH))
        right.addLine(to: CGPoint(x: t.x, y: t.y + halfH + height))
        right.addLine(to: CGPoint(x: t.x + halfW, y: t.y + height))
        right.closeSubpath()

        let lit = mix(color, (1, 1, 1), glow)
        canvas.fill(left, with: .color(Color(red: color.r * 0.78, green: color.g * 0.78, blue: color.b * 0.78).opacity(alpha)))
        canvas.fill(right, with: .color(Color(red: color.r * 0.64, green: color.g * 0.64, blue: color.b * 0.64).opacity(alpha)))
        canvas.fill(topFace, with: .color(Color(red: lit.r, green: lit.g, blue: lit.b).opacity(alpha)))
    }

    private func mix(_ a: RGB, _ b: RGB, _ t: Double) -> RGB {
        (a.r + (b.r - a.r) * t, a.g + (b.g - a.g) * t, a.b + (b.b - a.b) * t)
    }

    private func easeOut(_ t: Double) -> Double { 1 - pow(1 - t, 3) }

    private func easeOutBack(_ t: Double) -> Double {
        let c1 = 1.70158, c3 = c1 + 1
        return 1 + c3 * pow(t - 1, 3) + c1 * pow(t - 1, 2)
    }
}

/// One line under the voxels that always says whether Forge is receiving
/// data or waiting on the AI, plus the running diff counts.
struct ForgeActivityStatus: View {
    let pulse: ForgeEditPulse
    let active: Bool
    @ObservedObject private var monitor = AIRequestMonitor.shared

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            VStack(spacing: 6) {
                HStack(spacing: 6) {
                    Circle()
                        .fill(statusColor(at: context.date))
                        .frame(width: 7, height: 7)
                    Text(statusText(at: context.date))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                        .monospacedDigit()
                }
                .accessibilityElement(children: .combine)
                HStack(spacing: 12) {
                    Text("+\(pulse.added)").foregroundColor(Color(red: 0.18, green: 0.64, blue: 0.31))
                    Text("\u{2212}\(pulse.removed)").foregroundColor(Color(red: 0.81, green: 0.13, blue: 0.18))
                    Text("~\(pulse.changed)").foregroundColor(Color(red: 0.83, green: 0.65, blue: 0.17))
                }
                .font(.caption.monospaced().weight(.semibold))
                .opacity(pulse.added + pulse.removed + pulse.changed == 0 ? 0.35 : 1)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(pulse.added) lines added, \(pulse.removed) removed, \(pulse.changed) edited")
            }
        }
    }

    private enum State { case receiving, waiting(Int), device, finished }

    private func state(at date: Date) -> State {
        guard active else { return .finished }
        guard monitor.inFlight > 0 else { return .device }
        let lastData = [monitor.lastDataAt, pulse.lastDataAt].compactMap { $0 }.max()
        if let lastData, date.timeIntervalSince(lastData) < 2 { return .receiving }
        let since = [monitor.waitingSince, lastData].compactMap { $0 }.max() ?? date
        return .waiting(max(0, Int(date.timeIntervalSince(since))))
    }

    private func statusColor(at date: Date) -> Color {
        switch state(at: date) {
        case .receiving: return Color(red: 0.18, green: 0.64, blue: 0.31)
        case .waiting(let seconds): return seconds > 60 ? .orange : .secondary
        case .device: return .accentColor
        case .finished: return .secondary
        }
    }

    private func statusText(at date: Date) -> String {
        switch state(at: date) {
        case .finished: return "Finished"
        case .device: return "Working on this device"
        case .receiving:
            return pulse.bytesPerSecond > 0 ? "Receiving code \u{00B7} " + Self.rate(pulse.bytesPerSecond) : "Receiving a response"
        case .waiting(let seconds):
            let clock = String(format: "%d:%02d", seconds / 60, seconds % 60)
            return seconds > 60 ? "Still waiting for the AI \u{00B7} \(clock)" : "Waiting for the AI \u{00B7} \(clock)"
        }
    }

    static func rate(_ bytesPerSecond: Double) -> String {
        if bytesPerSecond >= 1024 { return String(format: "%.1f KB/s", bytesPerSecond / 1024) }
        return "\(Int(bytesPerSecond)) B/s"
    }
}
