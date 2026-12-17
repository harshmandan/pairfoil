import Foundation
import Testing
@testable import Pairfoil

struct LifelineTests {
    /// The Now Playing reader and the phone drive's watcher restart their
    /// helper with the same lifeline. Given the Pipe itself, the second launch
    /// threw and crashed Pairfoil.
    @Test func helpersCanBeLaunchedAgainWithTheSameLifeline() throws {
        let lifeline = Lifeline()
        for _ in 1...3 {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/true")
            process.standardInput = lifeline.input
            process.standardOutput = FileHandle.nullDevice
            try process.run()
            process.waitUntilExit()
            #expect(process.terminationStatus == 0)
        }
    }
}
