// Copyright (c) 2026 James Lopez
// SPDX-License-Identifier: GPL-3.0-or-later

#if os(macOS) || os(Linux)
#if os(macOS)
import Darwin
#elseif canImport(Musl)
import Musl
#else
import Glibc
#endif
import XCTest
@testable import SwiftTerm

final class LaunchDirectoryReportTests: XCTestCase {
    func testPendingUntilChildReportsThenStable() throws {
        let report = try XCTUnwrap(LaunchDirectoryReport(requested: "/work", fallback: "/home"))
        for descriptor in [report.reader, report.writer] {
            XCTAssertGreaterThan(descriptor, STDERR_FILENO)
            XCTAssertEqual(fcntl(descriptor, F_GETFD), FD_CLOEXEC)
        }
        XCTAssertEqual(report.sample(), .pending("/work"))
        XCTAssertEqual(report.sample(), .pending("/work"))
        var primary: Int32 = 0
        let size = MemoryLayout<Int32>.size
        XCTAssertEqual(write(report.writer, &primary, size), size)
        // Another fork can still hold a writer. No EOF is needed for success.
        XCTAssertEqual(report.sample(), .ready("/work"))
        report.finishWriting()
        XCTAssertEqual(report.reader, -1)
        XCTAssertEqual(report.writer, -1)
        XCTAssertEqual(report.sample(childExited: true), .ready("/work"))
    }

    func testInterruptedLaunchNeverConfirmsAnInheritedDirectory() throws {
        let report = try XCTUnwrap(LaunchDirectoryReport(requested: "/work", fallback: nil))
        XCTAssertNil(report.sample(childExited: true))
        report.finishWriting()
        XCTAssertNil(report.sample())
    }
}
#endif
