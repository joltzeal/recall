import SwiftUI

/// Use in an existing control, or center in the empty content area on first load.
public struct RecallLoading: View {
    private let label: String
    private let showsLabel: Bool
    private let delayed: Bool
    @State private var visible = false
    @Environment(\.controlSize) private var size

    public init(_ label: String, showsLabel: Bool = false, delayed: Bool = false) {
        self.label = label
        self.showsLabel = showsLabel
        self.delayed = delayed
    }

    public var body: some View {
        if delayed {
            indicator.opacity(visible ? 1 : 0)
                .accessibilityHidden(!visible)
                .task {
                    do { try await Task.sleep(for: Motion.loadingDelay) } catch { return }
                    visible = true
                }
                .onDisappear { visible = false }
        } else {
            indicator
        }
    }

    private var indicator: some View {
        HStack(spacing: 6) {
            ProgressView()
                .progressViewStyle(.circular)
                .controlSize(size == .mini ? .mini : .small)
            if showsLabel {
                Text(verbatim: label).lineLimit(1).monospacedDigit()
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: label))
        .recallHelp(label)
    }
}


/// Report work to the enclosing header without inserting a row in the content.
struct LoadingActivity: PreferenceKey {
    static let defaultValue: String? = nil

    static func reduce(value: inout String?, nextValue: () -> String?) {
        value = value ?? nextValue()
    }
}

/// A measured value, such as completed tasks on a board.
struct RecallProgress: View {
    let value: Double
    let total: Double

    var body: some View {
        ProgressView(value: value, total: total).progressViewStyle(.linear)
    }
}
