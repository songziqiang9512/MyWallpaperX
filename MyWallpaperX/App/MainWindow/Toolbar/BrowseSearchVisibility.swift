import AppKit
import Combine

@MainActor
func observeBrowseSearchVisibility(in window: NSWindow, steam: SteamWorkshopBrowseControls,
                                   pixabay: PixabayBrowseControls) -> AnyCancellable {
    let changes = [window.publisher(for: \.isVisible, options: [.new]).map { _ in true }.eraseToAnyPublisher()]
        + [NSWindow.willMiniaturizeNotification, NSWindow.didMiniaturizeNotification, NSWindow.didDeminiaturizeNotification].map {
            NotificationCenter.default.publisher(for: $0, object: window)
                .map { $0.name != NSWindow.willMiniaturizeNotification }.eraseToAnyPublisher()
        } + [NSApplication.didHideNotification, NSApplication.didUnhideNotification].map {
            NotificationCenter.default.publisher(for: $0, object: NSApp).map { _ in true }.eraseToAnyPublisher()
        }
    return Publishers.MergeMany(changes).receive(on: DispatchQueue.main).sink { [weak steam, weak pixabay] canSubmit in
        steam?.windowVisibilityChanged(canSubmit: canSubmit)
        pixabay?.windowVisibilityChanged(canSubmit: canSubmit)
    }
}
