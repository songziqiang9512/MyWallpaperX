import Foundation

@MainActor final class WallpaperLibrarySelectionProbe {
    var state = WallpaperLibrarySelectionState()

    var binding: WallpaperLibrarySelectionBinding {
        .init(current: { self.state }, commit: { next in
            guard next.sessionID == self.state.sessionID else { return nil }
            if next != self.state {
                self.state = next
                self.state.sessionID = UUID()
            }
            return self.state.sessionID
        })
    }
}
