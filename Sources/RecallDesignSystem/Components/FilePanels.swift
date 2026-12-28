import AppKit
import SwiftUI
import UniformTypeIdentifiers

@MainActor
enum RecallFilePanel {
    enum Kind { case file, directory, filesAndDirectories }

    static func open(_ kind: Kind = .file, title: String? = nil, prompt: String? = nil,
                     message: String? = nil, multiple: Bool = false, createDirectories: Bool = false,
                     resolveAliases: Bool = true, showHidden: Bool = false, level: NSWindow.Level? = nil,
                     types: [UTType] = []) -> [URL] {
        let panel = NSOpenPanel()
        panel.canChooseFiles = kind != .directory
        panel.canChooseDirectories = kind != .file
        panel.allowsMultipleSelection = multiple
        if createDirectories { panel.canCreateDirectories = true }
        panel.resolvesAliases = resolveAliases
        panel.showsHiddenFiles = showHidden
        if !types.isEmpty { panel.allowedContentTypes = types }
        if let title { panel.title = title }
        if let prompt { panel.prompt = prompt }
        if let message { panel.message = message }
        if let level { panel.level = level }
        return panel.runModal() == .OK ? panel.urls : []
    }

    static func save(name: String, title: String? = nil, level: NSWindow.Level? = nil) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = name
        if let title { panel.title = title }
        if let level { panel.level = level }
        return panel.runModal() == .OK ? panel.url : nil
    }
}

extension View {
    func recallFileImporter(isPresented: Binding<Bool>, types: [UTType], multiple: Bool = false,
                            onCompletion: @escaping (Result<[URL], Error>) -> Void) -> some View {
        fileImporter(isPresented: isPresented, allowedContentTypes: types,
                     allowsMultipleSelection: multiple, onCompletion: onCompletion)
    }
}
