import AppKit

MainActor.assumeIsolated {
    let configDirectory = ConfigurationStore.resolveDefaultConfigDirectory(
        arguments: CommandLine.arguments,
        environment: ProcessInfo.processInfo.environment
    )

    // One Orbital per configuration directory: a duplicate asks the running copy to open its launcher and quits
    // before creating a menu bar icon or registering the shortcut.
    guard let instanceLock = SingleInstanceLock.acquire(configDirectory: configDirectory) else {
        SingleInstanceLock.notifyRunningInstance(configDirectory: configDirectory)
        FileHandle.standardError.write(Data("Orbital is already running for \(configDirectory.path); opened it instead.\n".utf8))
        exit(0)
    }

    let app = NSApplication.shared
    let controller = AppController(configDirectory: configDirectory)
    app.delegate = controller
    withExtendedLifetime((controller, instanceLock)) {
        app.run()
    }
}
