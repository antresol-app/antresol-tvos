/// `work` for each key, `atMost` at a time, with what is done by `deadline`: the rest is cancelled (a
/// download stops at once) or not started. A key whose work answers nil is left out.
public func collect<Key: Hashable & Sendable, Value: Sendable>(
    _ keys: [Key], atMost: Int, until deadline: ContinuousClock.Instant,
    _ work: @escaping @Sendable (Key) async -> Value?
) async -> [Key: Value] {
    await withTaskGroup(of: (Key?, Value?).self) { group in
        var pending = ContinuousClock.now < deadline ? keys[...] : []
        var running = 0
        var result: [Key: Value] = [:]
        func startNext() {
            guard ContinuousClock.now < deadline, let key = pending.popFirst() else { return }
            running += 1
            group.addTask { (key, await work(key)) }
        }
        for _ in 0..<max(1, atMost) { startNext() }
        guard running > 0 else { return result }
        group.addTask {
            try? await Task.sleep(until: deadline, clock: .continuous)
            return (nil, nil)
        }
        for await (key, value) in group {
            guard let key else {
                pending = []
                group.cancelAll()
                continue
            }
            running -= 1
            if let value { result[key] = value }
            startNext()
            // All done: the timer need not run out.
            if running == 0 { group.cancelAll() }
        }
        return result
    }
}
