import Foundation

/// A generated batch, stored compactly (12 bytes per address). Strings are only
/// created on demand for the rows that are displayed.
public struct MACBatch: Sendable {
    public var addresses: [UInt64]
    public var vendorIDs: [UInt32]
    /// Wall-clock generation time.
    public var duration: Duration

    public init(addresses: [UInt64] = [], vendorIDs: [UInt32] = [], duration: Duration = .zero) {
        self.addresses = addresses
        self.vendorIDs = vendorIDs
        self.duration = duration
    }

    public var count: Int { addresses.count }

    public var addressesPerSecond: Double {
        let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
        return seconds > 0 ? Double(count) / seconds : 0
    }

    /// Generates `count` addresses in chunks, reporting progress after each chunk and
    /// stopping with `CancellationError` when the task is cancelled. Call it from a
    /// background task: the work itself is synchronous CPU work.
    public static func generate(
        count: Int,
        generator: MACGenerator,
        chunkSize: Int = 1 << 16,
        progress: @Sendable (Int) async -> Void = { _ in }
    ) async throws -> MACBatch {
        var generator = generator
        var addresses = [UInt64](repeating: 0, count: count)
        var vendorIDs = [UInt32](repeating: 0, count: count)
        let clock = ContinuousClock()
        var elapsed = Duration.zero
        var done = 0
        while done < count {
            try Task.checkCancellation()
            let n = min(chunkSize, count - done)
            let start = clock.now
            addresses.withUnsafeMutableBufferPointer { a in
                vendorIDs.withUnsafeMutableBufferPointer { v in
                    generator.fill(addresses: UnsafeMutableBufferPointer(rebasing: a[done..<done + n]),
                                   vendorIDs: UnsafeMutableBufferPointer(rebasing: v[done..<done + n]))
                }
            }
            elapsed += clock.now - start
            done += n
            await progress(done)
        }
        return MACBatch(addresses: addresses, vendorIDs: vendorIDs, duration: elapsed)
    }
}

/// Throughput measurements reported by `macgen bench`.
public enum Benchmark {
    public struct Result: Sendable {
        public let name: String
        public let count: Int
        public let duration: Duration

        public var addressesPerSecond: Double {
            let seconds = Double(duration.components.seconds) + Double(duration.components.attoseconds) / 1e18
            return seconds > 0 ? Double(count) / seconds : 0
        }
    }

    /// Generation only (no formatting).
    public static func generate(name: String, count: Int, generator: MACGenerator) -> Result {
        var generator = generator
        let chunk = 1 << 14
        var addresses = [UInt64](repeating: 0, count: chunk)
        var vendorIDs = [UInt32](repeating: 0, count: chunk)
        var checksum: UInt64 = 0
        let duration = ContinuousClock().measure {
            var remaining = count
            while remaining > 0 {
                let n = min(chunk, remaining)
                generator.fill(addresses: &addresses, vendorIDs: &vendorIDs, count: n)
                checksum &+= addresses[n - 1]
                remaining -= n
            }
        }
        blackHole(checksum)
        return Result(name: name, count: count, duration: duration)
    }

    /// Generation plus formatting into a 64 KB buffer (output discarded).
    public static func generateAndEncode(name: String, count: Int, generator: MACGenerator, encoder: LineEncoder) -> Result {
        var generator = generator
        let chunk = 1 << 12
        var addresses = [UInt64](repeating: 0, count: chunk)
        var vendorIDs = [UInt32](repeating: 0, count: chunk)
        var buffer = [UInt8](repeating: 0, count: 1 << 16)
        var bytes = 0
        let duration = ContinuousClock().measure {
            var remaining = count
            while remaining > 0 {
                let n = min(chunk, remaining)
                generator.fill(addresses: &addresses, vendorIDs: &vendorIDs, count: n)
                var start = 0
                while start < n {
                    let (consumed, written) = addresses.withUnsafeBufferPointer { a in
                        vendorIDs.withUnsafeBufferPointer { v in
                            buffer.withUnsafeMutableBytes { out in
                                encoder.encode(addresses: UnsafeBufferPointer(rebasing: a[start..<n]),
                                               vendorIDs: UnsafeBufferPointer(rebasing: v[start..<n]),
                                               into: out)
                            }
                        }
                    }
                    bytes &+= written
                    start += consumed
                }
                remaining -= n
            }
        }
        blackHole(UInt64(bytes) &+ UInt64(buffer[0]))
        return Result(name: name, count: count, duration: duration)
    }

    /// Lookup throughput over random addresses.
    public static func lookup(name: String, count: Int, registry: Registry) -> Result {
        var rng = Xoshiro256PlusPlus(seed: 1)
        var checksum: UInt64 = 0
        let duration = ContinuousClock().measure {
            registry.withView { view in
                for _ in 0..<count {
                    checksum &+= UInt64(view.vendorID(for: rng.next() & MACAddress.bitMask))
                }
            }
        }
        blackHole(checksum)
        return Result(name: name, count: count, duration: duration)
    }

    @inline(never)
    static func blackHole(_ value: UInt64) {
        if value == 0x1234_5678_9ABC_DEF0 { print("") }
    }
}
