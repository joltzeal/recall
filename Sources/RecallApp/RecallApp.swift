import RecallComposition
import RecallShell
import SwiftUI

@main
enum RecallMain {
    @MainActor static func main() async {
        if Composition.isProjectCommand { await Composition.runProjectCommand() }
        RecallApp.main()
    }
}

struct RecallApp: App {
    @NSApplicationDelegateAdaptor(RecallApplicationDelegate.self) private var application

    var body: some Scene {
        RecallScenes(application: application, start: Composition.start)
    }
}
