import SwiftUI

@main
struct LureHoursApp: App {
    @StateObject private var store = FishingStore()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(store)
        }
    }
}
