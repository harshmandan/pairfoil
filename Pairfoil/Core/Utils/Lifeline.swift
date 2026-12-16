//
//  Lifeline.swift
//  Pairfoil
//
//  A pipe that helper processes read as standard input. Nothing is written
//  to it; it reaches end of file when Pairfoil exits, however it exits, so a
//  helper that waits on it stops with Pairfoil.
//

import Foundation

nonisolated final class Lifeline: Sendable {
    private let pipe = Pipe()

    /// What to give a Process as standard input. The read handle, not the
    /// Pipe: given a Pipe, Process closes the parent's read end after launch,
    /// and the next launch then throws an NSFileHandle exception that Swift
    /// can't catch. A FileHandle is left open for the next helper.
    var input: FileHandle { pipe.fileHandleForReading }
}
