//  For licensing see accompanying LICENSE.md file.
//  Copyright © 2024 Argmax, Inc. All rights reserved.

import SwiftUI
#if os(macOS)
import AXMacUI
#endif

@main
struct WhisperAXApp: App {
    var body: some Scene {
        WindowGroup {
            #if os(macOS)
            AXMacRoot()                     // fork：Mac 新界面（AXKit/AXMacUI）
                .frame(minWidth: 960, minHeight: 640)
            #else
            ContentView()                   // iOS 暂沿用上游界面
            #endif
        }
    }
}
