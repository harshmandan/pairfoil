//
//  PhotoBatch.swift
//  Pairfoil
//
//  Fetching several photos whole for one action (copy, save, open, Quick
//  Look), one after another, with progress by bytes and a Cancel that stops
//  the download under way, not just the ones after it.
//

import Foundation

@MainActor
@Observable
final class PhotoBatch: Identifiable {
    enum Purpose: Sendable {
        case copy, save, open, quickLook
    }

    let id = UUID()
    let purpose: Purpose
    let photos: [PhonePhoto]
    /// Photos fetched so far.
    private(set) var done = 0
    /// From 0 to 1, by bytes: one video can outweigh a hundred photos.
    private(set) var fraction: Double = 0
    private(set) var isCancelled = false

    @ObservationIgnored private var task: Task<[URL], Error>?
    @ObservationIgnored private let sizes: [Int64]

    /// Fetches one photo whole, reporting the fraction of it fetched.
    typealias Fetch = @MainActor (PhonePhoto, @escaping @Sendable (Double) -> Void) async throws -> URL

    init(purpose: Purpose, photos: [PhonePhoto]) {
        self.purpose = purpose
        self.photos = photos
        sizes = photos.map { max($0.size, 1) }
    }

    /// Fetches every photo in order. Throws CancellationError once
    /// cancelled, whatever had arrived.
    func run(_ fetch: @escaping Fetch) async throws -> [URL] {
        // Holds the batch until the last photo is in: short, and the
        // gallery holds it meanwhile anyway.
        let task = Task { @MainActor in
            var urls: [URL] = []
            for (index, photo) in self.photos.enumerated() {
                try Task.checkCancellation()
                let url = try await fetch(photo) { part in
                    Task { @MainActor in self.report(index: index, part: part) }
                }
                urls.append(url)
                self.done = index + 1
                self.fraction = Self.fraction(sizes: self.sizes, done: self.done, current: 0)
            }
            return urls
        }
        self.task = task
        let urls = try await task.value
        if isCancelled { throw CancellationError() }
        return urls
    }

    func cancel() {
        isCancelled = true
        task?.cancel()
    }

    private func report(index: Int, part: Double) {
        // A report that comes after its photo finished would move the bar back.
        guard index == done else { return }
        fraction = Self.fraction(sizes: sizes, done: done, current: part)
    }

    /// The share of all the bytes fetched: the first `done` photos whole,
    /// and `current` of the next one.
    nonisolated static func fraction(sizes: [Int64], done: Int, current: Double) -> Double {
        let total = sizes.reduce(0, +)
        guard total > 0 else { return 1 }
        let finished = sizes.prefix(done).reduce(0, +)
        let partial = done < sizes.count ? Double(sizes[done]) * min(max(current, 0), 1) : 0
        return min(1, (Double(finished) + partial) / Double(total))
    }
}
