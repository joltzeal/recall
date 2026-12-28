import SwiftUI

/// The value identifies a choice even if several records share the same display name.
struct RecallSelect<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    var showsLabel = false
    var symbol: String?
    var compact = false
    var placeholder: String?
    var disabledValues: Set<Value> = []

    var current: String {
        options.first { $0.value == selection }?.title ?? placeholder ?? title
    }

    var body: some View {
        HStack(spacing: 8) {
            if showsLabel { Text(verbatim: title).foregroundStyle(Palette.secondary) }
            RecallSelectTrigger(title: title, current: current, selection: $selection, options: options,
                                disabledValues: disabledValues, compact: compact) {
                MenuTitle(title: current, symbol: symbol)
            }
        }
    }
}

struct RecallSelectTrigger<Value: Hashable, Label: View>: View {
    let title: String
    let current: String
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    var disabledValues: Set<Value> = []
    var compact = false
    @ViewBuilder let label: () -> Label
    @State private var presented = false

    var body: some View {
        DropdownTrigger(presented: $presented, compact: compact, label: label)
            .recallDropdown(isPresented: $presented) {
                DropdownChoices(options: options, disabled: disabledValues, selected: [selection]) { value in
                    selection = value
                    presented = false
                }
            }
            .disabled(options.isEmpty)
            .accessibilityLabel(title).accessibilityValue(current)
            .recallHelp(current)
    }
}

struct RecallMultiSelect<Value: Hashable>: View {
    let title: String
    @Binding var selection: Set<Value>
    let options: [(value: Value, title: String)]
    var clearTitle = L10n.text("清空选择")

    @State private var presented = false

    var summary: String {
        guard !selection.isEmpty else { return title }
        let names = Dictionary(options.map { ($0.value, $0.title) }, uniquingKeysWith: { first, _ in first })
        return selection.map { names[$0] ?? L10n.text("不可用") }.sorted().joined(separator: "、")
    }

    var body: some View {
        DropdownButton(title: summary, presented: $presented)
            .recallDropdown(isPresented: $presented) {
                DropdownChoices(options: options, selected: selection, multiple: true, clearTitle: clearTitle, clear: {
                    selection.removeAll()
                    presented = false
                }) { value in
                    if !selection.insert(value).inserted { selection.remove(value) }
                }
            }
            .disabled(options.isEmpty && selection.isEmpty)
            .accessibilityLabel(title).accessibilityValue(summary).recallHelp(summary)
    }
}

struct RecallSearchSelect<Value: Hashable>: View {
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, title: String)]
    @State private var presented = false

    var body: some View {
        let current = options.first { $0.value == selection }?.title ?? title
        DropdownButton(title: current, presented: $presented)
            .disabled(options.isEmpty)
            .accessibilityLabel(title).accessibilityValue(current).recallHelp(current)
            .recallDropdown(isPresented: $presented) {
                RecallSearchOptions(title: title, current: selection, options: options) { choice in
                    selection = choice
                    presented = false
                }
                .padding(ControlMetrics.popoverInset).frame(width: ControlMetrics.popoverWidth)
            }
    }
}

private struct DropdownChoices<Value: Hashable>: View {
    let options: [(value: Value, title: String)]
    var disabled: Set<Value> = []
    let selected: Set<Value>
    var multiple = false
    var clearTitle: String?
    var clear: (() -> Void)?
    let select: (Value) -> Void
    @State private var index = 0
    @State private var navigating = false
    @FocusState private var focused: Bool

    var body: some View {
        let values = options.map(\.value).filter { !disabled.contains($0) }
        let choices = SearchChoices(term: "", values: values)
        VStack(spacing: 4) {
            if !options.isEmpty {
                ScrollViewReader { scroll in
                    PopoverList(count: options.count) {
                        ForEach(options, id: \.value) { option in
                            PopoverChoice(title: option.title, selected: selected.contains(option.value),
                                          multiple: multiple) {
                                navigating = false
                                select(option.value)
                            }
                            .disabled(disabled.contains(option.value))
                            .choiceFocus(navigating && focused && values.indices.contains(index) && values[index] == option.value)
                        }
                    }
                    .onChange(of: values, initial: true) {
                        index = values.firstIndex(where: selected.contains) ?? 0
                        if values.indices.contains(index) { scroll.scrollTo(values[index], anchor: .center) }
                        focused = true
                    }
                    .onChange(of: index) {
                        if values.indices.contains(index) { scroll.scrollTo(values[index]) }
                    }
                    .background {
                        Color.clear
                            .focusable()
                            .focusEffectDisabled()
                            .focused($focused)
                            .onKeyPress(keys: [.upArrow, .downArrow, .return, .space]) { key in
                                guard values.indices.contains(index) else { return .ignored }
                                if key.key == .return || key.key == .space {
                                    select(values[index])
                                } else {
                                    navigating = true
                                    index = choices.move(from: index, by: key.key == .upArrow ? -1 : 1)
                                }
                                return .handled
                            }
                    }
                }
            }
            if let clearTitle, let clear {
                if !options.isEmpty { Divider() }
                RecallButton(action: clear) {
                    Text(clearTitle).frame(maxWidth: .infinity, alignment: .leading)
                }.disabled(selected.isEmpty)
            }
        }
        .padding(ControlMetrics.menuInset)
        .frame(width: ControlMetrics.dropdownWidth(for: options.map(\.title)))
    }
}

private extension View {
    func choiceFocus(_ active: Bool) -> some View {
        overlay {
            if active {
                RoundedRectangle(cornerRadius: ControlMetrics.radius)
                    .strokeBorder(Palette.focus, lineWidth: 2).allowsHitTesting(false)
            }
        }
    }
}

struct SearchChoices<Value: Hashable>: Equatable {
    let term: String
    let values: [Value]

    func initialIndex(for current: Value) -> Int {
        term.isEmpty ? values.firstIndex(of: current) ?? 0 : 0
    }

    func move(from index: Int, by delta: Int) -> Int {
        max(0, min(values.count - 1, index + delta))
    }
}

struct RecallSearchOptions<Value: Hashable>: View {
    let title: String
    let current: Value
    let options: [(value: Value, title: String)]
    let select: (Value) -> Void
    @State private var query = ""
    @State private var index = 0
    @State private var navigating = false
    @FocusState private var focused: Bool

    var body: some View {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        let matches = term.isEmpty ? options : options.filter { $0.title.localizedStandardContains(term) }
        let choices = SearchChoices(term: term, values: matches.map(\.value))
        VStack(spacing: 6) {
            RecallSearchField(L10n.text("搜索%@", title), text: $query, size: .compact, focus: $focused)
                .onAppear { focused = true }
                .recallSearchKeys { step in
                    guard !matches.isEmpty else { return .ignored }
                    navigating = true
                    index = choices.move(from: index, by: step)
                    return .handled
                } submit: {
                    if matches.indices.contains(index) { select(matches[index].value) }
                }
            if matches.isEmpty {
                PopoverEmpty(symbol: "Search", message: L10n.text("没有匹配的%@", title))
            } else {
                ScrollViewReader { proxy in
                    PopoverList(count: matches.count) {
                        ForEach(matches, id: \.value) { option in
                            PopoverChoice(title: option.title, selected: current == option.value) {
                                select(option.value)
                            }
                            .choiceFocus(navigating && focused && matches.indices.contains(index) && matches[index].value == option.value)
                        }
                    }
                    .onChange(of: choices, initial: true) {
                        navigating = false
                        index = choices.initialIndex(for: current)
                        if matches.indices.contains(index) { proxy.scrollTo(matches[index].value) }
                    }
                    .onChange(of: index) {
                        if matches.indices.contains(index) { proxy.scrollTo(matches[index].value) }
                    }
                }
            }
        }
    }
}

struct RecallSegmentedControl<Value: Hashable>: View {
    @Namespace private var indicator
    let title: String
    @Binding var selection: Value
    let options: [(value: Value, title: String)]

    var body: some View {
        HStack(spacing: 2) {
            ForEach(options, id: \.value) { option in
                let current = selection == option.value
                RecallButton { selection = option.value } label: {
                    Text(verbatim: option.title).lineLimit(1)
                        .padding(.horizontal, ControlMetrics.inset)
                        .frame(maxWidth: .infinity, minHeight: ControlMetrics.compactHeight)
                }
                .buttonStyle(FlatButton(.fitted))
                .background {
                    if current {
                        RoundedRectangle(cornerRadius: ControlMetrics.radius, style: .continuous)
                            .fill(Palette.selected)
                            .matchedGeometryEffect(id: "selection", in: indicator)
                    }
                }
                .foregroundStyle(current ? Palette.ink : Palette.muted)
                .accessibilityAddTraits(current ? .isSelected : [])
            }
        }
        .recallAnimation(Motion.selection, value: selection)
        .font(ContentFont.caption).padding(3)
        .background(Palette.section, in: RoundedRectangle(cornerRadius: ControlMetrics.rowRadius, style: .continuous))
        .accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}
