import SwiftUI

/// Full-screen Forge build progress: an animated work ring, the current step,
/// a short trail of finished steps, and controls to skip optional steps (web
/// research, API checks, UI redesign, icon, artwork, app checks) or stop.
struct ForgeSimpleProgress: View {
    let title: String
    let explanation: String
    let active: Bool
    let runs: [ForgeWorkRun]
    var recentSteps: [String] = []
    /// Name of the optional step that can be skipped right now, if any.
    var skippableStep: String? = nil
    var onSkip: (() -> Void)? = nil
    var onStop: (() -> Void)? = nil
    var onHurry: (() -> Void)? = nil

    @State private var pulse = false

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

    var body: some View {
        VStack(spacing: 24) {
            Spacer(minLength: 12)
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(0.10))
                    .frame(width: 236, height: 236)
                    .scaleEffect(pulse ? 1.06 : 0.94)
                    .blur(radius: 10)
                ForgeWorkRing(runs: runs, active: active)
                    .frame(height: 205)
            }
            VStack(spacing: 12) {
                Text(title)
                    .font(.title2.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .id(title)
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                            removal: .move(edge: .top).combined(with: .opacity)))
                Text(explanation)
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                    .id(explanation)
                    .transition(.opacity)
            }
            .frame(maxWidth: 520)
            .accessibilityElement(children: .combine)

            if !finishedSteps.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(finishedSteps, id: \.self) { step in
                        Label {
                            Text(step).font(.footnote).foregroundStyle(.secondary).lineLimit(1)
                        } icon: {
                            Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                        }
                        .transition(.htmlRise)
                    }
                }
                .frame(maxWidth: 360, alignment: .leading)
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .htmlGlassCard(cornerRadius: 18)
            }
            Spacer(minLength: 12)
            controls
        }
        .padding(.horizontal, 28)
        .padding(.vertical, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            ZStack {
                Color(uiColor: .systemBackground)
                RadialGradient(colors: [Color.accentColor.opacity(0.10), .clear],
                               center: .center, startRadius: 20, endRadius: 420)
            }
            .ignoresSafeArea()
        )
        .animation(HTMLAppMotion.fluid, value: title)
        .animation(HTMLAppMotion.fluid, value: explanation)
        .animation(HTMLAppMotion.bouncy, value: skippableStep)
        .animation(HTMLAppMotion.fluid, value: finishedSteps)
        .onAppear {
            guard active, !HTMLAppMotion.reduceMotion else { return }
            withAnimation(HTMLAppMotion.ambient) { pulse = true }
        }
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
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                    }
                    .htmlGlassButtonStyle(prominent: true)
                    .accessibilityHint("Continues the build without this optional step.")
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
                if let onHurry {
                    Button(action: onHurry) {
                        Label("Hurry Up", systemImage: "bolt.fill")
                            .font(.subheadline.weight(.semibold))
                            .padding(.vertical, 4)
                    }
                    .htmlGlassButtonStyle()
                    .transition(.scale(scale: 0.85).combined(with: .opacity))
                }
                if let onStop {
                    Button(role: .destructive, action: onStop) {
                        Label("Stop", systemImage: "stop.fill")
                            .font(.subheadline.weight(.semibold))
                            .padding(.vertical, 4)
                    }
                    .htmlGlassButtonStyle()
                }
            }
        }
        .controlSize(.large)
    }
}
