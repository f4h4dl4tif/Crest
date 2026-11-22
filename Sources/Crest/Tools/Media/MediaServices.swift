import Foundation

/// Background work for the Media group (Home, Now Playing, Calendar, Reminders, Weather).
enum MediaServices {
    static func start() {
        NowPlayingService.shared.start()
        EventKitService.shared.start()
        WeatherService.shared.start()
    }
}
