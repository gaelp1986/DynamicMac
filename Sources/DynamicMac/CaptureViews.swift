import SwiftUI

/// In macOS's own colors: orange for the microphone, green for the camera.
struct CaptureIcons: View {
    let capture: Capture

    var body: some View {
        HStack(spacing: 5) {
            if capture.camera { Image(systemName: "video.fill").foregroundStyle(.green) }
            if capture.mic { Image(systemName: "mic.fill").foregroundStyle(.orange) }
        }
        .help(capture.summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(capture.summary)
    }
}

/// Either side of the notch: what is in use, and by which app if macOS says.
struct CaptureCompact: View {
    @ObservedObject var service: CaptureService

    var body: some View {
        HStack(spacing: 0) {
            CaptureIcons(capture: service.current)
            Spacer()
            if let icon = service.current.appIcon {
                Image(nsImage: icon).resizable().frame(width: 18, height: 18).accessibilityHidden(true)
            } else {
                Circle().fill(service.current.camera ? .green : .orange).frame(width: 7, height: 7).accessibilityHidden(true)
            }
        }
    }
}
