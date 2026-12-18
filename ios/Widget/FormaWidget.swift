import WidgetKit
import SwiftUI
import ActivityKit
import AppIntents

private let yellow = Color(red: 0.961, green: 0.812, blue: 0.290)

@main
struct FormaWidgetBundle: WidgetBundle {
    var body: some Widget {
        FormaLiveActivity()
        FormaTodayWidget()
        FormaDietActivity()
    }
}

private struct RestLabel: View {
    let st: FormaWorkoutAttributes.ContentState
    var big = false
    var body: some View {
        if let end = st.restEnd, end > Date() {
            Text(timerInterval: Date()...end, countsDown: true)
                .monospacedDigit()
                .font(big ? .system(size: 34, weight: .bold, design: .rounded) : .system(size: 15, weight: .semibold, design: .rounded))
                .foregroundColor(yellow)
                .multilineTextAlignment(.trailing)
        } else {
            Text(big ? "Vai" : st.setInfo)
                .font(big ? .system(size: 28, weight: .bold, design: .rounded) : .caption)
                .foregroundColor(yellow)
        }
    }
}

private struct ActionButtons: View {
    var body: some View {
        HStack(spacing: 10) {
            Button(intent: SetDoneIntent()) {
                Label("Serie fatta", systemImage: "checkmark")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity)
            }
            .tint(yellow)
            .foregroundColor(.black)
            Button(intent: AddRestIntent()) {
                Text("+15 s")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 62)
            }
            .tint(Color.white.opacity(0.18))
            Button(intent: MicIntent()) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 34)
            }
            .tint(Color.white.opacity(0.18))
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
    }
}

private struct LockView: View {
    let st: FormaWorkoutAttributes.ContentState
    let title: String
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(title.uppercased())
                        .font(.system(size: 11, weight: .bold))
                        .foregroundColor(yellow)
                    Text(st.exercise)
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.white)
                        .lineLimit(1)
                    Text(st.setInfo + (st.next.isEmpty ? "" : " · Poi: " + st.next))
                        .font(.system(size: 12))
                        .foregroundColor(.white.opacity(0.7))
                        .lineLimit(1)
                }
                Spacer()
                RestLabel(st: st, big: true)
            }
            ProgressView(value: Double(st.done), total: Double(max(st.total, 1)))
                .tint(yellow)
            ActionButtons()
        }
        .padding(16)
    }
}

struct FormaLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: FormaWorkoutAttributes.self) { ctx in
            LockView(st: ctx.state, title: ctx.attributes.title)
                .activityBackgroundTint(Color.black.opacity(0.88))
                .activitySystemActionForegroundColor(yellow)
        } dynamicIsland: { ctx in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(ctx.state.exercise).font(.system(size: 15, weight: .bold)).lineLimit(1)
                        Text(ctx.state.setInfo).font(.system(size: 11)).foregroundColor(.white.opacity(0.7))
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    RestLabel(st: ctx.state, big: true)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ActionButtons()
                }
            } compactLeading: {
                Image(systemName: "dumbbell.fill").foregroundColor(yellow)
            } compactTrailing: {
                RestLabel(st: ctx.state).frame(maxWidth: 52)
            } minimal: {
                Image(systemName: "timer").foregroundColor(yellow)
            }
            .keylineTint(yellow)
        }
    }
}
