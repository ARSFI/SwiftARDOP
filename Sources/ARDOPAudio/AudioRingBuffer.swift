//
//  AudioRingBuffer.swift
//  ARDOPAudio
//
//  Single-producer, single-consumer lock-free ring of Float samples.  One
//  side is a real-time audio callback, the other the modem's worker.  Both
//  operations are wait-free and never allocate.
//

import Synchronization

public final class ARDOPAudioRingBuffer: @unchecked Sendable {
    // Storage is written only by the producer in [write, read + capacity)
    // and read only by the consumer in [read, write); the atomics publish
    // those ranges with acquire/release ordering.
    private let storage: UnsafeMutablePointer<Float>
    public let capacity: Int
    private let writeIndex = Atomic<Int>(0)
    private let readIndex = Atomic<Int>(0)
    /// Samples the producer could not store because the ring was full.
    public let overflowCount = Atomic<Int>(0)

    public init(capacity: Int) {
        precondition(capacity > 0)
        self.capacity = capacity
        storage = .allocate(capacity: capacity)
        storage.initialize(repeating: 0, count: capacity)
    }

    deinit {
        storage.deallocate()
    }

    public var availableToRead: Int {
        writeIndex.load(ordering: .acquiring) - readIndex.load(ordering: .acquiring)
    }

    /// Producer side.  Stores as much as fits and returns the count stored.
    @discardableResult
    public func write(_ source: UnsafePointer<Float>, count: Int) -> Int {
        let write = writeIndex.load(ordering: .relaxed)
        let read = readIndex.load(ordering: .acquiring)
        let room = capacity - (write - read)
        let stored = min(count, room)
        for index in 0 ..< stored {
            storage[(write + index) % capacity] = source[index]
        }
        writeIndex.store(write + stored, ordering: .releasing)
        if stored < count { overflowCount.add(count - stored, ordering: .relaxed) }
        return stored
    }

    @discardableResult
    public func write(_ samples: [Float]) -> Int {
        samples.withUnsafeBufferPointer { buffer in
            guard let base = buffer.baseAddress else { return 0 }
            return write(base, count: buffer.count)
        }
    }

    /// Consumer side.  Copies up to `count` samples and returns the count copied.
    @discardableResult
    public func read(into destination: UnsafeMutablePointer<Float>, count: Int) -> Int {
        let read = readIndex.load(ordering: .relaxed)
        let write = writeIndex.load(ordering: .acquiring)
        let copied = min(count, write - read)
        for index in 0 ..< copied {
            destination[index] = storage[(read + index) % capacity]
        }
        readIndex.store(read + copied, ordering: .releasing)
        return copied
    }

    /// Consumer side, allocating: everything currently available.
    public func readAll() -> [Float] {
        let count = availableToRead
        guard count > 0 else { return [] }
        return [Float](unsafeUninitializedCapacity: count) { buffer, initialized in
            initialized = read(into: buffer.baseAddress!, count: count)
        }
    }

    /// Consumer side: drops everything currently queued.
    public func discardAll() {
        readIndex.store(writeIndex.load(ordering: .acquiring), ordering: .releasing)
    }
}
