// Copyright (c) 2026 James Lopez
// SPDX-License-Identifier: GPL-3.0-or-later

#if !SWIFTTERM_EMBEDDED && !os(WASI) && !os(iOS) && !os(tvOS) && !os(Windows) && !os(Android)
#if canImport(Darwin)
import Darwin
#elseif canImport(Musl)
import Musl
#else
import Glibc
#endif

/// The requested directory until chdir completes, then the directory the child
/// entered or the final errno. A ready path is a launch fact, not a live cwd.
public enum LocalProcessLaunchDirectory: Equatable, Sendable {
    case pending(String)
    case ready(String)
    case failed(Int32)
}

/// One result per fork, independent of the PTY and the program's exit code.
/// Owned by the launch thread until published under LocalProcess's session lock.
final class LaunchDirectoryReport {
    private(set) var reader: Int32
    private(set) var writer: Int32
    private let requested: String
    private let fallback: String?
    private var result: LocalProcessLaunchDirectory?

    init?(requested: String, fallback: String?) {
        var ends: [Int32] = [-1, -1]
        guard pipe(&ends) == 0 else { return nil }
        defer {
            let saved = errno
            close(ends[0])
            close(ends[1])
            errno = saved
        }
        // forkpty installs the slave on 0...2. Neither child nor host can
        // use a standard stream as the report channel, even with closed stdio.
        guard fcntl(ends[0], F_SETFL, O_NONBLOCK) == 0 else { return nil }
        let input = fcntl(ends[0], F_DUPFD_CLOEXEC, 3)
        guard input >= 0 else { return nil }
        let output = fcntl(ends[1], F_DUPFD_CLOEXEC, 3)
        guard output >= 0 else {
            let failure = errno
            close(input)
            errno = failure
            return nil
        }
        reader = input
        writer = output
        self.requested = requested
        self.fallback = fallback
        result = .pending(requested)
    }

    deinit {
        finishWriting()
        if reader >= 0 { close(reader) }
    }

    func finishWriting() {
        if writer >= 0 { close(writer) }
        writer = -1
    }

    func sample(childExited: Bool = false) -> LocalProcessLaunchDirectory? {
        guard reader >= 0 else { return result }
        // A single write smaller than PIPE_BUF is atomic. Do not wait for EOF:
        // another concurrent fork can briefly hold a copy of the writer.
        var code: Int32 = 0
        let size = MemoryLayout.size(ofValue: code)
        var count: Int
        repeat { count = read(reader, &code, size) } while count < 0 && errno == EINTR
        if count < 0 && errno == EAGAIN && !childExited { return result }
        close(reader)
        reader = -1
        if count != size {
            // The child can be terminated before it reaches chdir.
            result = nil
        } else if code == 0 {
            result = .ready(requested)
        } else if code == -1, let fallback {
            result = .ready(fallback)
        } else {
            result = .failed(code)
        }
        return result
    }
}
#endif
