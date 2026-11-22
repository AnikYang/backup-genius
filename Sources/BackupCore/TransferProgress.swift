import Foundation

extension Work {
    func pointWork(clones: Bool) -> Double {
        clones || kind != .sync ? Double(blockSize) : estimatedWork
    }

    var estimatedWork: Double {
        let size = kind == .sync && stamp?.kind == .regular ? stamp?.size ?? 0 : 0
        // Reserve work for metadata and transaction publication as well as data I/O.
        return Double(blockSize) + 2 * Double(size)
    }
}

// Preparation workers and the transaction writer report I/O while a timer samples it.
final class TransferProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var total: Double
    private let started: Double
    private var completed: Double = 0
    private var batch: Double = 0
    private var batchIO: Double = 0
    private var written: Double = 0
    private var sampledAt: Double
    private var sampledWork: Double = 0
    private var sampledWritten: Double = 0
    private var observedIO: Double = 0
    private var sampledIO: Double = 0
    private var recentRate: Double?
    private var remaining: Double?
    private var writeRate: Double?
    private var lastWorkAt: Double

    init(total: Double, at time: Double) {
        self.total = total
        started = time
        sampledAt = time
        lastWorkAt = time
    }

    func beginBatch(_ work: Double) { lock.withLock { batch = work; batchIO = 0 } }

    // Drop archive work when comparison proves that the restore point can reuse the file.
    func omit(_ work: Double) { lock.withLock { total = max(completed, total - work) } }

    func finishPlan() { lock.withLock { total = completed; batch = 0; batchIO = 0 } }

    func record(read: Int = 0, written: Int = 0) {
        lock.withLock {
            let amount = Double(read) + Double(written)
            observedIO += amount
            batchIO += amount
            self.written += Double(written)
        }
    }

    func finishBatch() {
        lock.withLock {
            completed += batch
            batch = 0
            batchIO = 0
        }
    }

    @discardableResult
    func sample(at time: Double, progress: inout SyncProgress) -> Bool {
        lock.withLock {
            let interval = time - sampledAt
            guard interval >= 0.2 else { return false }
            // Keep some work outstanding until the prepared batch commits.
            let work = completed + min(batchIO, batch * 0.8)
            let elapsed = time - started
            let nextWork = max(0, work - sampledWork) / interval
            let nextWrite = (written - sampledWritten) / interval
            let advanced = nextWork > 0
            if advanced || observedIO > sampledIO { lastWorkAt = time }
            let writeWeight = min(1, interval / 2)
            writeRate = (writeRate ?? nextWrite) * (1 - writeWeight) + nextWrite * writeWeight
            progress.writeBytesPerSecond = nextWrite == 0 ? 0 : writeRate

            // ETA uses the whole run, with a slower local trend to adapt to sustained changes.
            let average = work / elapsed
            let trendWeight = -expm1(-interval / 40)
            recentRate = (recentRate ?? average) * (1 - trendWeight) + nextWork * trendWeight
            if elapsed >= 5, work > 0, work < total, time - lastWorkAt < 45 {
                if advanced {
                    let rate = 0.75 * average + 0.25 * (recentRate ?? average)
                    let target = (total - work) / rate
                    if let previous = remaining {
                        let countdown = max(1, previous - interval)
                        let correction = (target - countdown) * -expm1(-interval / 12)
                        let limit = max(1, countdown * 0.035) * interval
                        remaining = max(1, countdown + min(limit, max(-limit, correction)))
                    } else if target.isFinite { remaining = max(1, target) }
                }
            } else { remaining = nil }
            progress.estimatedSecondsRemaining = remaining
            sampledAt = time
            sampledWork = work
            sampledWritten = written
            sampledIO = observedIO
            return true
        }
    }
}
