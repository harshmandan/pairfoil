//
//  FinderOpener.swift
//  Pairfoil
//
//  Opens a phone drive in Finder without Pairfoil being the app that
//  accesses it.
//
//  Every ordinary way of opening the drive is checked against Pairfoil's
//  "files on a network volume" permission, and asks the first time:
//  NSWorkspace.open and activateFileViewerSelecting read the folder in
//  Pairfoil's own process before Finder gets it, and so does an Apple event
//  to Finder; `open` and `open -a Finder`, started by Pairfoil, read it too,
//  and macOS holds Pairfoil responsible for any tool it starts. So `open` is
//  started as its own responsible process: `open` hands the folder to
//  Finder, and Finder reads it under its own access.
//

import Darwin
import Foundation

nonisolated enum FinderOpener {
    /// Opens `path` in Finder. Waits for `open` to finish, so call it off
    /// the main thread: Finder's reads of a phone drive go through Pairfoil,
    /// and answering them can need the main thread.
    static func open(_ path: String) {
        if spawnDisclaimed("/usr/bin/open", [path]) { return }
        // Without a way to disclaim, `open` is still better than nothing;
        // macOS may then ask about network volumes, and it's the user's click.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        process.arguments = [path]
        try? process.run()
        process.waitUntilExit()
    }

    private typealias SetDisclaim = @convention(c) (UnsafeMutablePointer<posix_spawnattr_t?>, Int32) -> Int32

    /// libsystem's private call that makes a child its own responsible
    /// process, the same one Terminal and Xcode use for what they start.
    /// Looked up at run time, so a macOS without it falls back to `Process`.
    private static let setDisclaim: SetDisclaim? = {
        guard let symbol = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "responsibility_spawnattrs_setdisclaim") else { return nil }
        return unsafeBitCast(symbol, to: SetDisclaim.self)
    }()

    /// Runs `tool` disclaimed and waits for it. False if it couldn't be
    /// started that way.
    @discardableResult
    static func spawnDisclaimed(_ tool: String, _ arguments: [String]) -> Bool {
        guard let setDisclaim else { return false }
        var attributes: posix_spawnattr_t?
        guard posix_spawnattr_init(&attributes) == 0 else { return false }
        defer { posix_spawnattr_destroy(&attributes) }
        guard setDisclaim(&attributes, 1) == 0 else { return false }
        // Only the descriptors below reach the child, not Pairfoil's sockets.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT))

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        for descriptor: Int32 in [0, 1, 2] {
            posix_spawn_file_actions_addopen(&actions, descriptor, "/dev/null", descriptor == 0 ? O_RDONLY : O_WRONLY, 0)
        }

        let argv = ([tool] + arguments).map { strdup($0) } + [nil]
        defer { argv.forEach { free($0) } }
        var pid: pid_t = 0
        guard posix_spawn(&pid, tool, &actions, &attributes, argv, environ) == 0 else { return false }
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 && errno == EINTR {}
        return true
    }
}
