import SwiftUI

@main
struct LiveInterpreterApp: App {
    @UIApplicationDelegateAdaptor(OrientationLockDelegate.self) private var appDelegate

    var body: some Scene {
        WindowGroup {
            RootView()
        }
    }
}
