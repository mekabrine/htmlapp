import SwiftUI

/// Full-screen Forge build progress: a voxel view of live edits, a status
/// line that says whether data is arriving, the current
/// step, a short trail of finished steps, and controls to skip optional steps
/// (web research, API checks, UI redesign, icon, artwork, app checks) or stop.
struct ForgeSimpleProgress: View {
    let title: String
    let explanation: String
    let active: Bool
    let runs: [ForgeWorkRun]
    var recentSteps: [String] = []
    /// Live diff counts and data heartbeat for the voxel view.
    var pulse = ForgeEditPulse()
    /// Name of the optional step that can be skipped right now, if any.
    var skippableStep: String? = nil
    var onSkip: (() -> Void)? = nil
    var onStop: (() -> Void)? = nil
    var onHurry: (() -> Void)? = nil

    @State private var appearedAt = Date()

    private var finishedSteps: [String] {
        let cleaned = recentSteps
            .filter { !$0.hasPrefix("AI: ") && $0 != title && $0 != "Preparing" }
        var unique: [String] = []
        for step in cleaned.reversed() where !unique.contains(step) {
            unique.append(step)
            if unique.count == 3 { break }
        }
        return unique.reversed()
    }

    private var startedAt: Date {
        runs.last(where: { $0.endedAt == nil })?.startedAt ?? appearedAt
    }

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 16)

            ForgeVoxelView(pulse: pulse, active: active)
                .frame(width: 230, height: 190)
                .padding(.bottom, 14)

            ForgeActivityStatus(pulse: pulse, active: active)
                .padding(.bottom, 6)

            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text("\(ForgeProgressDial.format(max(0, context.date.timeIntervalSince(startedAt)))) elapsed")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
                    .monospacedDigit()
            }
            .padding(.bottom, 26)

            VStack(spacing: 8) {
                Text(title)
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .id(title)
                    .transition(.asymmetric(insertion: .offset(y: 8).combined(with: .opacity),
                                            removal: .offset(y: -8).combined(with: .opacity)))
                Text(explanation)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .id(explanation)
                    .transition(.opacity)
            }
            .frame(maxWidth: 420)
            .accessibilityElement(children: .combine)

            if !finishedSteps.isEmpty {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(finishedSteps, id: \.self) { step in
                        HStack(spacing: 10) {
                            Image(systemName: "checkmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 16)
                            Text(step)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        .transition(.htmlRise)
                    }
                }
                .frame(maxWidth: 320, alignment: .leading)
                .padding(.top, 28)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Finished: \(finishedSteps.joined(separator: ", "))")
            }

            Spacer(minLength: 16)
            controls
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(uiColor: .systemBackground).ignoresSafeArea())
        .animation(HTMLAppMotion.fluid, value: title)
        .animation(HTMLAppMotion.fluid, value: explanation)
        .animation(HTMLAppMotion.bouncy, value: skippableStep)
        .animation(HTMLAppMotion.fluid, value: finishedSteps)
    }

    @ViewBuilder private var controls: some View {
        HTMLGlassGroup(spacing: 10) {
            HStack(spacing: 10) {
                if let skippableStep, let onSkip {
                    Button {
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onSkip()
                    } label: {
                        Label("Skip \(skippableStep.lowercased())", systemImage: "forward.fill")
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .htmlGlassButtonStyle(prominent: true)
                    .accessibilityHint("Continues the build without this optional step.")
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
                if let onHurry {
                    Button(action: onHurry) {
                        Label("Hurry Up", systemImage: "bolt.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    .htmlGlassButtonStyle()
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
                if let onStop {
                    Button(role: .destructive, action: onStop) {
                        Label("Stop", systemImage: "stop.fill")
                            .font(.subheadline.weight(.semibold))
                    }
                    .htmlGlassButtonStyle()
                }
            }
        }
        .controlSize(.large)
    }
}

/// A thin track with one moving arc and the elapsed time in the middle.
/// No glow, no color coding — the screen's text says what's happening.
struct ForgeProgressDial: View {
    let startedAt: Date
    let active: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !active)) { context in
            let elapsed = max(0, context.date.timeIntervalSince(startedAt))
            let spin = HTMLAppMotion.reduceMotion ? 0 : elapsed.truncatingRemainder(dividingBy: 1.6) / 1.6 * 360
            ZStack {
                Circle()
                    .stroke(Color.primary.opacity(0.08), lineWidth: 3)
                if active {
                    Circle()
                        .trim(from: 0, to: 0.24)
                        .stroke(Color.accentColor, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .rotationEffect(.degrees(spin - 90))
                }
                VStack(spacing: 2) {
                    Text(Self.format(elapsed))
                        .font(.system(.title2, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                    Text(active ? "Working" : "Done")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(active ? "Working" : "Done")
    }

    static func format(_ seconds: TimeInterval) -> String {
        let total = Int(seconds)
        return String(format: "%d:%02d", total / 60, total % 60)
    }
}
