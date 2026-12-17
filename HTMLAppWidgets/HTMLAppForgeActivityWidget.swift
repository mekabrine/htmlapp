import SwiftUI
import WidgetKit
import ActivityKit

/// Forge's own Live Activity: a branded card on the Lock Screen and a
/// Dynamic Island that shows the current stage, a stage stepper, live elapsed
/// time and forward-only progress, ending on a success state.
@available(iOS 16.2, *)
struct HTMLAppForgeActivityWidget: Widget {
    private static let gradient = LinearGradient(colors: [Color(red: 0.36, green: 0.30, blue: 0.95),
                                                          Color(red: 0.70, green: 0.32, blue: 0.95)],
                                                 startPoint: .topLeading, endPoint: .bottomTrailing)
    private static let accent = Color(red: 0.62, green: 0.55, blue: 1.0)
    private static let success = Color(red: 0.30, green: 0.85, blue: 0.48)

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: HTMLAppForgeActivityAttributes.self) { context in
            lockScreen(context)
                .padding(16)
                .activityBackgroundTint(Color(red: 0.09, green: 0.08, blue: 0.16))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(URL(string: "htmlapp://forge"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    badge(context, size: 40)
                        .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    VStack(spacing: 2) {
                        Text(heading(context))
                            .font(.headline)
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(context.state.phase)
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.7))
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    percent(context)
                        .font(.title3.weight(.bold))
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 10) {
                        stepper(context)
                        HStack {
                            elapsed(context)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.white.opacity(0.7))
                            Spacer()
                            Text(context.state.finished == true ? "Tap to review" : "Building in HTMLApp")
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.7))
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
                }
            } compactLeading: {
                Image(systemName: symbol(context))
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(context.state.finished == true ? Self.success : Self.accent)
            } compactTrailing: {
                if context.state.finished == true {
                    Image(systemName: "checkmark")
                        .font(.system(size: 13, weight: .bold))
                        .foregroundStyle(Self.success)
                } else {
                    percent(context)
                        .font(.caption.weight(.semibold))
                        .frame(maxWidth: 40)
                }
            } minimal: {
                ring(context)
            }
            .keylineTint(context.state.finished == true ? Self.success : Self.accent)
            .widgetURL(URL(string: "htmlapp://forge"))
        }
    }

    // MARK: Pieces

    private func heading(_ context: ActivityViewContext<HTMLAppForgeActivityAttributes>) -> String {
        if context.state.finished == true { return context.attributes.isEdit ? "Edit ready" : "App ready" }
        if context.state.failed == true { return "Forge stopped" }
        return context.attributes.isEdit ? "Editing" : "Forging"
    }

    private func symbol(_ context: ActivityViewContext<HTMLAppForgeActivityAttributes>) -> String {
        if context.state.finished == true { return "checkmark.circle.fill" }
        if context.state.failed == true { return "stop.circle.fill" }
        let stages = HTMLAppForgeStages.all
        return stages[min(max(context.state.stage ?? 0, 0), stages.count - 1)].symbol
    }

    private func badge(_ context: ActivityViewContext<HTMLAppForgeActivityAttributes>, size: CGFloat) -> some View {
        Image(systemName: symbol(context))
            .font(.system(size: size * 0.45, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(
                RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                    .fill(context.state.finished == true
                          ? AnyShapeStyle(Self.success)
                          : AnyShapeStyle(Self.gradient))
            )
    }

    @ViewBuilder
    private func percent(_ context: ActivityViewContext<HTMLAppForgeActivityAttributes>) -> some View {
        let value = Text("\(Int((context.state.progress * 100).rounded()))%")
            .monospacedDigit()
            .foregroundColor(context.state.finished == true ? Self.success : .white)
        if #available(iOS 17.0, *) {
            value.contentTransition(.numericText())
        } else {
            value
        }
    }

    @ViewBuilder
    private func elapsed(_ context: ActivityViewContext<HTMLAppForgeActivityAttributes>) -> some View {
        if let started = context.attributes.startedAt, context.state.finished != true {
            HStack(spacing: 4) {
                Image(systemName: "clock")
                Text(started, style: .timer)
            }
        } else if context.state.finished == true {
            Label("Done", systemImage: "checkmark")
        } else {
            EmptyView()
        }
    }

    private func ring(_ context: ActivityViewContext<HTMLAppForgeActivityAttributes>) -> some View {
        Gauge(value: min(max(context.state.progress, 0), 1)) {
            EmptyView()
        } currentValueLabel: {
            Image(systemName: context.state.finished == true ? "checkmark" : "sparkles")
                .font(.system(size: 9, weight: .bold))
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .tint(context.state.finished == true ? Self.success : Self.accent)
    }

    private func stepper(_ context: ActivityViewContext<HTMLAppForgeActivityAttributes>) -> some View {
        let stages = HTMLAppForgeStages.all
        let current = context.state.finished == true ? stages.count : (context.state.stage ?? 0)
        return VStack(spacing: 5) {
            HStack(spacing: 0) {
                ForEach(stages.indices, id: \.self) { index in
                    ZStack {
                        Circle()
                            .fill(index < current ? Self.success : index == current ? Self.accent : Color.white.opacity(0.18))
                            .frame(width: index == current ? 20 : 16, height: index == current ? 20 : 16)
                        Image(systemName: index < current ? "checkmark" : stages[index].symbol)
                            .font(.system(size: index == current ? 9 : 7, weight: .bold))
                            .foregroundStyle(.white)
                    }
                    if index < stages.count - 1 {
                        Capsule()
                            .fill(index < current ? Self.success : Color.white.opacity(0.18))
                            .frame(height: 3)
                    }
                }
            }
            HStack(spacing: 0) {
                ForEach(stages.indices, id: \.self) { index in
                    Text(stages[index].title)
                        .font(.system(size: 9, weight: index == current ? .bold : .regular))
                        .foregroundStyle(index <= current ? Color.white : Color.white.opacity(0.5))
                        .frame(maxWidth: .infinity, alignment: index == 0 ? .leading : index == stages.count - 1 ? .trailing : .center)
                }
            }
        }
    }

    private func lockScreen(_ context: ActivityViewContext<HTMLAppForgeActivityAttributes>) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                badge(context, size: 44)
                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.title?.isEmpty == false ? context.attributes.title! : heading(context))
                        .font(.headline)
                        .foregroundStyle(.white)
                        .lineLimit(1)
                    Text(context.state.phase)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.75))
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                VStack(alignment: .trailing, spacing: 2) {
                    percent(context).font(.title2.weight(.bold))
                    elapsed(context)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            ProgressView(value: min(max(context.state.progress, 0), 1))
                .tint(context.state.finished == true ? Self.success : Self.accent)
            stepper(context)
            if context.isStale && context.state.finished != true {
                Text("Open HTMLApp to keep Forge running.")
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.6))
            }
        }
    }
}
