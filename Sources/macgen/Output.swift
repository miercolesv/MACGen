import Darwin

/// Reusable 64 KB output buffer flushed to stdout with fwrite.
/// A closed pipe (e.g. `macgen -n 1e9 | head`) ends the process quietly.
struct OutputBuffer {
    static let capacity = 1 << 16

    /// stdout without stdio buffering: our own buffer already batches writes.
    nonisolated(unsafe) static let stream: UnsafeMutablePointer<FILE> = {
        signal(SIGPIPE, SIG_IGN)
        let stream = fdopen(STDOUT_FILENO, "w")!
        setvbuf(stream, nil, _IONBF, 0)
        return stream
    }()

    var bytes = [UInt8](repeating: 0, count: OutputBuffer.capacity)
    var used = 0

    var free: Int { bytes.count - used }

    mutating func flush() {
        guard used > 0 else { return }
        let count = used
        let written = bytes.withUnsafeBytes { fwrite($0.baseAddress!, 1, count, Self.stream) }
        used = 0
        if written < count { Self.writeFailed() }
    }

    /// Appends raw bytes, flushing first if needed.
    mutating func append(_ data: UnsafeRawBufferPointer) {
        if data.count > free { flush() }
        if data.count > bytes.count {
            if fwrite(data.baseAddress!, 1, data.count, Self.stream) < data.count { Self.writeFailed() }
            return
        }
        let offset = used
        bytes.withUnsafeMutableBytes { out in
            (out.baseAddress! + offset).copyMemory(from: data.baseAddress!, byteCount: data.count)
        }
        used += data.count
    }

    mutating func append(_ string: String) {
        var string = string
        string.withUTF8 { append(UnsafeRawBufferPointer($0)) }
    }

    static func writeFailed() -> Never {
        let error = errno
        if error == EPIPE { exit(0) }   // reader went away: not an error for a generator
        fputs("macgen: write error: \(String(cString: strerror(error)))\n", stderr)
        exit(1)
    }
}

/// Prints a line to stderr (diagnostics and statistics, never mixed into stdout).
func printError(_ message: String) {
    fputs(message + "\n", stderr)
}
