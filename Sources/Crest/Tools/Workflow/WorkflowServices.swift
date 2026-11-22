import Foundation

/// Background start-up for the Workflow tools (Colour Picker, Meeting mode).
enum WorkflowServices {
    static func start() {
        _ = ColorPickerService.shared          // load saved history/format
        MeetingMode.shared.bootstrap()         // restore a meeting interrupted by a quit
    }
}
