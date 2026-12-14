import Foundation

/// Several threads may submit; only the crypto service's serial queue may drain.
/// Jobs are extracted before calling them: no lock is held across encryption or a network operation.
final class CryptoFirstLane {
    private let lock = NSLock()
    private var waiting: [() -> Void] = []

    func add(_ job: @escaping () -> Void) {
        lock.lock()
        waiting.append(job)
        lock.unlock()
    }

    @discardableResult
    func drain(limit: Int = 8) -> Int {
        guard limit > 0 else { return 0 }
        var count = 0
        while count < limit {
            lock.lock()
            let next = waiting.isEmpty ? nil : waiting.removeFirst()
            lock.unlock()
            guard let next else { break }
            next()
            count += 1
        }
        return count
    }
}
