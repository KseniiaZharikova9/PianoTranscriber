//
//  PianoTranscriberApp.swift
//  PianoTranscriber
//
//  Created by Kseniya Zharikova on 10/03/2026.
//

import SwiftUI

@main
struct PianoTranscriberApp: App {
    var body: some Scene {
        WindowGroup {
            LiveTranscriptionView()
        }
        .windowResizability(.contentMinSize)
    }
}
