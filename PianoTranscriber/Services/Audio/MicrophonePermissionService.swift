//
//  MicrophonePermissionService.swift
//  PianoTranscriber
//

import AVFoundation

enum MicrophonePermissionState: Sendable {
    case undetermined
    case denied
    case granted
}

final class MicrophonePermissionService {
    func currentState() -> MicrophonePermissionState {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized:
            return .granted
        case .denied, .restricted:
            return .denied
        case .notDetermined:
            return .undetermined
        @unknown default:
            return .denied
        }
    }

    func requestAccess() async -> Bool {
        await withCheckedContinuation { continuation in
            AVCaptureDevice.requestAccess(for: .audio) { granted in
                continuation.resume(returning: granted)
            }
        }
    }
}
