// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Crest",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "Crest",
            path: "Sources/Crest",
            linkerSettings: [
                .linkedFramework("Carbon"),
                .linkedFramework("IOKit"),
                .linkedFramework("EventKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreLocation"),
                .linkedFramework("ServiceManagement"),
                .linkedFramework("UserNotifications"),
                .linkedFramework("ScreenCaptureKit"),
            ]
        )
    ]
)
