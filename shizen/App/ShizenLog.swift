//
//  ShizenLog.swift
//  shizen
//
//  Debug-only console logging. Compiled to a no-op in Release so diagnostic output
//  never ships. Use in place of a bare `print(...)` in app code.
//

import Foundation

@inline(__always)
func shizenLog(
    _ items: Any...,
    separator: String = " ",
    terminator: String = "\n"
) {
    #if DEBUG
    let line = items.map { String(describing: $0) }.joined(separator: separator)
    print(line, terminator: terminator)
    #endif
}
