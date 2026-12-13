//  For licensing see accompanying LICENSE.md file.
//  Copyright © 2024 Argmax, Inc. All rights reserved.

import SwiftUI
#if os(macOS)
import AXMacUI
#endif

@main
struct WhisperAXApp: App {
    var body: some Scene {
        #if os(macOS)
        AXMacScene()                        // fork：Mac 新界面 + 菜单栏快速录音（AXKit/AXMacUI）
        #else
        WindowGroup {
            ContentView()                   // iOS 暂沿用上游界面
        }
        #endif
    }
}
