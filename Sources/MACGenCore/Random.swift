/// xoshiro256++ 1.0 by David Blackman and Sebastiano Vigna (public domain reference:
/// https://prng.di.unimi.it/xoshiro256plusplus.c). Fast, 256 bits of state, not
/// cryptographically secure. Use `SystemRandomNumberGenerator` when that matters.
public struct Xoshiro256PlusPlus: RandomNumberGenerator, Sendable, Hashable {
    @usableFromInline var s0: UInt64
    @usableFromInline var s1: UInt64
    @usableFromInline var s2: UInt64
    @usableFromInline var s3: UInt64

    /// Seeds the 256-bit state from a 64-bit seed with SplitMix64, as recommended by the authors.
    public init(seed: UInt64) {
        var sm = SplitMix64(state: seed)
        s0 = sm.next(); s1 = sm.next(); s2 = sm.next(); s3 = sm.next()
    }

    /// Seeds from the system's secure generator.
    public init() {
        var system = SystemRandomNumberGenerator()
        self.init(seed: system.next())
    }

    @inlinable @inline(__always)
    public mutating func next() -> UInt64 {
        let result = (s0 &+ s3).rotatedLeft(23) &+ s0
        let t = s1 << 17
        s2 ^= s0
        s3 ^= s1
        s1 ^= s2
        s0 ^= s3
        s2 ^= t
        s3 = s3.rotatedLeft(45)
        return result
    }
}

/// SplitMix64, used to expand a 64-bit seed into xoshiro state.
public struct SplitMix64: RandomNumberGenerator, Sendable {
    public var state: UInt64

    public init(state: UInt64) { self.state = state }

    @inlinable
    public mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

extension UInt64 {
    @inlinable @inline(__always)
    func rotatedLeft(_ k: UInt64) -> UInt64 { (self << k) | (self >> (64 &- k)) }
}

/// Where random numbers come from.
public enum RandomSource: Sendable, Hashable {
    /// xoshiro256++ seeded from the system generator (fast, different every run).
    case fast
    /// xoshiro256++ with a fixed seed (reproducible).
    case seeded(UInt64)
    /// `SystemRandomNumberGenerator` (cryptographically secure, slower).
    case secure
}
