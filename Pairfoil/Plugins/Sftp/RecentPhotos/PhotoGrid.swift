//
//  PhotoGrid.swift
//  Pairfoil
//
//  The Photos page's logic, apart from its views so tests can reach it:
//  date sections, how much of an album the grid holds, and selection.
//

import Foundation

// MARK: - Date sections

/// A run of photos taken in one period, newest first: a heading and the
/// range of the album's photos under it.
nonisolated struct PhotoSection: Identifiable, Equatable, Sendable {
    enum Period: Hashable, Sendable {
        case today
        case yesterday
        /// A day of the last week, by its start.
        case day(Date)
        case month(year: Int, month: Int)
    }

    let period: Period
    /// Indices into the album's photos.
    let range: Range<Int>

    var id: Period { period }
}

nonisolated enum PhotoSections {
    /// Today, yesterday, a weekday for the rest of the last week, then
    /// months, as Photos on the Mac and phone galleries group them. A date
    /// ahead of now (a phone clock that's off) counts as today.
    static func period(of date: Date, now: Date, calendar: Calendar) -> PhotoSection.Period {
        let today = calendar.startOfDay(for: now)
        let day = calendar.startOfDay(for: date)
        let daysAgo = calendar.dateComponents([.day], from: day, to: today).day ?? 0
        switch daysAgo {
        case ...0: return .today
        case 1: return .yesterday
        case 2...6: return .day(day)
        default:
            let parts = calendar.dateComponents([.year, .month], from: date)
            return .month(year: parts.year ?? 0, month: parts.month ?? 0)
        }
    }

    /// Sections over the first `count` photos, which are newest first.
    static func sections(_ photos: [PhonePhoto], count: Int? = nil, now: Date = Date(),
                         calendar: Calendar = .current) -> [PhotoSection] {
        let end = min(count ?? photos.count, photos.count)
        var result: [PhotoSection] = []
        var start = 0
        var current: PhotoSection.Period?
        // Photos of one day share a period, so the calendar is asked only
        // when the day changes, not once per photo.
        var day: Range<Date>?
        for index in 0..<end {
            let date = photos[index].modified
            if let day, day.contains(date) { continue }
            let dayStart = calendar.startOfDay(for: date)
            day = dayStart..<(calendar.date(byAdding: .day, value: 1, to: dayStart) ?? dayStart.addingTimeInterval(86_400))
            let period = period(of: date, now: now, calendar: calendar)
            if period != current {
                if let current { result.append(PhotoSection(period: current, range: start..<index)) }
                current = period
                start = index
            }
        }
        if let current { result.append(PhotoSection(period: current, range: start..<end)) }
        return result
    }

    static func title(of period: PhotoSection.Period, calendar: Calendar = .current) -> String {
        switch period {
        case .today: return String(localized: "Today")
        case .yesterday: return String(localized: "Yesterday")
        case .day(let date): return date.formatted(.dateTime.weekday(.wide))
        case .month(let year, let month):
            let date = calendar.date(from: DateComponents(year: year, month: month, day: 1)) ?? Date()
            return date.formatted(.dateTime.month(.wide).year())
        }
    }
}

// MARK: - Paging

/// How many of an album's photos the grid holds. All of them are listed,
/// but a grid of 20,000 cells is slow to lay out, so it grows a page at a
/// time as the end comes into view: scrolling back through time never
/// stops, and only what has been scrolled to costs anything.
nonisolated struct PhotoPaging: Equatable, Sendable {
    static let pageSize = 300

    private(set) var shown: Int

    init(total: Int = 0) {
        shown = min(total, Self.pageSize)
    }

    /// A cell came into view. Within half a page of the end, another page
    /// is added, so it's laid out before it's reached. True if it grew.
    mutating func appeared(index: Int, total: Int) -> Bool {
        guard shown < total, index >= shown - Self.pageSize / 2 else { return false }
        shown = min(total, shown + Self.pageSize)
        return true
    }

    /// Makes sure the grid holds `index`, as when the keyboard moves to it
    /// or Select All reaches the end. True if it grew.
    mutating func reveal(index: Int, total: Int) -> Bool {
        let needed = min(total, (index / Self.pageSize + 1) * Self.pageSize)
        guard needed > shown else { return false }
        shown = needed
        return true
    }

    /// The album changed size: never more than it has, and a first page
    /// at least.
    mutating func update(total: Int) {
        shown = min(total, max(shown, Self.pageSize))
    }
}

// MARK: - Selection

/// Which photos are selected, as Finder's icon view does it: a click
/// selects one, ⌘-click adds or removes one, shift-click or shift-arrow
/// selects the run from the last plain or ⌘ click.
nonisolated struct PhotoSelection: Equatable, Sendable {
    private(set) var selected: Set<PhonePhoto> = []
    /// Where a shift-click's run starts.
    private(set) var anchor: PhonePhoto?
    /// Where the keyboard is: the last photo clicked or moved to.
    private(set) var focus: PhonePhoto?
    /// What was selected when the anchor was set, which a run adds to.
    private var base: Set<PhonePhoto> = []

    var isEmpty: Bool { selected.isEmpty }
    var count: Int { selected.count }

    func contains(_ photo: PhonePhoto) -> Bool { selected.contains(photo) }

    mutating func click(_ photo: PhonePhoto) {
        selected = [photo]
        setAnchor(photo)
    }

    /// The keyboard's place moves to `photo` without selecting it, as
    /// stepping through the viewer does.
    mutating func focus(on photo: PhonePhoto) {
        setAnchor(photo)
    }

    mutating func toggle(_ photo: PhonePhoto) {
        if selected.contains(photo) { selected.remove(photo) } else { selected.insert(photo) }
        setAnchor(photo)
        // The run from here starts from what's selected now, this one
        // included only if it was just added.
        base = selected.subtracting([photo])
    }

    mutating func extend(to photo: PhonePhoto, in order: [PhonePhoto]) {
        guard let anchor, let from = order.firstIndex(of: anchor), let to = order.firstIndex(of: photo) else {
            click(photo)
            return
        }
        selected = base.union(order[min(from, to)...max(from, to)])
        focus = photo
    }

    /// Arrow keys: moves the focus `offset` photos (a row is the number of
    /// columns), selecting it, or with shift the run to it. Returns where
    /// it went.
    @discardableResult
    mutating func move(by offset: Int, in order: [PhonePhoto], extending: Bool) -> PhonePhoto? {
        guard !order.isEmpty else { return nil }
        let current = focus.flatMap { order.firstIndex(of: $0) }
        let index: Int
        if let current {
            index = min(max(current + offset, 0), order.count - 1)
        } else {
            index = offset < 0 ? order.count - 1 : 0
        }
        let target = order[index]
        if extending, anchor != nil { extend(to: target, in: order) } else { click(target) }
        return target
    }

    mutating func selectAll(_ order: [PhonePhoto]) {
        selected = Set(order)
        if focus.map(selected.contains) != true { focus = order.first }
        anchor = anchor ?? order.first
        base = []
    }

    mutating func clear() {
        selected = []
        anchor = nil
        focus = nil
        base = []
    }

    /// Drops photos no longer in the album, after a refresh or a change of
    /// album.
    mutating func keep(only present: Set<PhonePhoto>) {
        selected.formIntersection(present)
        base.formIntersection(present)
        if let anchor, !present.contains(anchor) { self.anchor = nil }
        if let focus, !present.contains(focus) { self.focus = nil }
    }

    /// The selection in the album's order, newest first.
    func ordered(in order: [PhonePhoto]) -> [PhonePhoto] {
        order.filter(selected.contains)
    }

    private mutating func setAnchor(_ photo: PhonePhoto) {
        anchor = photo
        focus = photo
        base = []
    }
}
