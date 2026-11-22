import AppKit

/// Background work for the System tools, started once at launch.
enum SystemServices {
    static func start() {
        TimerService.shared.resume()          // finish/republish timers that ran while Crest was closed
        WaterReminder.shared.start()          // hourly-ish hydration nudges
        NightLight.shared.bootstrap()         // schedule, wake/display re-apply, restore on quit

        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { _ in
            KeepAwake.shared.stop()
            if ScreenRecorder.shared.isRecording {
                // Give the writer a moment to finalize the movie so it stays playable.
                let sem = DispatchSemaphore(value: 0)
                ScreenRecorder.shared.stop { _ in sem.signal() }
                let deadline = Date().addingTimeInterval(2)
                while sem.wait(timeout: .now()) == .timedOut && Date() < deadline {
                    RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.05))
                }
            }
        }
    }
}
