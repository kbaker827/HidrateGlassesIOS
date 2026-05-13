import SwiftUI

@main
struct HidrateGlassesApp: App {

    @StateObject private var viewModel = HydrationViewModel()

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(viewModel)
                .environmentObject(viewModel.bleManager)
                .environmentObject(viewModel.apiService)
                .environmentObject(viewModel.bridgeService)
        }
    }
}
