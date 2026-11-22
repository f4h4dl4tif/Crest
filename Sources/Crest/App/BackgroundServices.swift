/// Each tool group starts its own background work (polling, watchers) here.
enum BackgroundServices {
    static func registerAll() {
        MediaServices.start()
        ProductivityServices.start()
        SystemServices.start()
        DataServices.start()
        AmbientServices.start()
        WorkflowServices.start()
    }
}
