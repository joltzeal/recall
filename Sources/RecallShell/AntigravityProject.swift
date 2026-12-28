import AppKit
import RecallContracts

// The desktop app accepts its local project ID in an open link. A folder may
// belong to more than one project, including a multi-folder workspace.
struct AntigravityProject: Decodable {
    struct Resources: Decodable {
        struct Item: Decodable {
            struct GitFolder: Decodable { let folderUri: String }
            let gitFolder: GitFolder?
            let folderUri: String?

            var path: String? {
                guard let raw = gitFolder?.folderUri ?? folderUri, let url = URL(string: raw),
                      url.isFileURL, ["", "localhost"].contains(url.host ?? "") else { return nil }
                return ProjectLocation.canonical(url.path)
            }
        }
        let resources: [Item]?
    }

    let id: String
    let projectResources: Resources

    static func link(for folder: URL, index: URL = FileManager.default.homeDirectoryForCurrentUser
        .appending(path: ".gemini/config/projects")) throws -> URL {
        guard let path = ProjectLocation.canonical(folder.path) else { throw WorkspaceError.unavailable }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
        let files = (try? FileManager.default.contentsOfDirectory(at: index, includingPropertiesForKeys: Array(keys))) ?? []
        var matches = Set<String>()
        for file in files where file.pathExtension == "json" {
            try Task.checkCancellation()
            guard let info = try? file.resourceValues(forKeys: keys), info.isRegularFile == true,
                  info.isSymbolicLink == false, let size = info.fileSize, size <= 1024 * 1024,
                  let data = try? Data(contentsOf: file),
                  let project = try? JSONDecoder().decode(Self.self, from: data),
                  UUID(uuidString: project.id) != nil,
                  project.projectResources.resources?.contains(where: { $0.path == path }) == true else { continue }
            matches.insert(project.id)
        }
        guard matches.count == 1, let id = matches.first,
              let link = URL(string: "antigravity://open?project=" + id) else {
            throw AntigravityFolderChoice(multiple: matches.count > 1)
        }
        return link
    }
}
