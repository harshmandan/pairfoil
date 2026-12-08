//
//  Binding+Selection.swift
//  Pairfoil
//

import SwiftUI

extension Binding where Value == Bool {
    /// True while `selection` is `id`, for a list where at most one row is
    /// open at a time, such as one reply field. Setting it true selects
    /// `id`; setting it false clears the selection only if `id` still holds
    /// it, so a row closing late can't close the one opened after it.
    init<ID: Hashable>(_ selection: Binding<ID?>, is id: ID) {
        self.init(get: { selection.wrappedValue == id },
                  set: { isOn in
                      if isOn {
                          selection.wrappedValue = id
                      } else if selection.wrappedValue == id {
                          selection.wrappedValue = nil
                      }
                  })
    }
}
