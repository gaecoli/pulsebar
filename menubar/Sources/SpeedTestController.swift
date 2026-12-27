import Foundation
import Combine

// MARK: - Real-Time Multi-Stream Network Speed Test (Cloudflare Edge, Ephemeral Zero-Disk Session)

final class SpeedTestController: NSObject, ObservableObject, URLSessionDataDelegate, URLSessionTaskDelegate {
    static let shared = SpeedTestController()

    enum Phase: String {
        case idle = "就绪"
        case ping = "测延迟"
        case download = "测下载"
        case upload = "测上传"
        case done = "测速完成"
        case failed = "测速失败"
    }

    struct SpeedSample: Identifiable {
        let id: Int
        let mbps: Double
    }

    @Published var phase: Phase = .idle
    @Published var progress: Double = 0
    @Published var liveMbps: Double = 0
    @Published var pingMs: Double?
    @Published var jitterMs: Double?
    @Published var downloadMbps: Double?
    @Published var uploadMbps: Double?
    @Published var samples: [SpeedSample] = []
    @Published var errorMessage: String?

    var isRunning: Bool {
        phase == .ping || phase == .download || phase == .upload
    }

    private let lock = NSLock()
    private var session: URLSession?
    private var activeTasks: [URLSessionTask] = []
    private var sampleTimer: DispatchSourceTimer?
    private var runID: Int = 0

    // Per-phase byte accounting (protected by lock)
    private var phaseStart: Date = Date()
    private var totalBytes: Int64 = 0
    private var windowBytes: Int64 = 0
    private var lastTickTime: Date = Date()
    private var finishedCount: Int = 0
    private var targetTasks: Int = 0
    private var onPhaseComplete: ((Double) -> Void)?
    private var maxPhaseDuration: TimeInterval = 6.0

    func start() {
        stop()
        runID += 1
        let currentRun = runID

        let cfg = URLSessionConfiguration.ephemeral
        cfg.urlCache = nil
        cfg.httpCookieStorage = nil
        cfg.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        cfg.timeoutIntervalForRequest = 12
        cfg.timeoutIntervalForResource = 15
        cfg.httpMaximumConnectionsPerHost = 6
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 4
        let sess = URLSession(configuration: cfg, delegate: self, delegateQueue: q)
        self.session = sess

        DispatchQueue.main.async {
            self.phase = .ping
            self.progress = 0.05
            self.liveMbps = 0
            self.pingMs = nil
            self.jitterMs = nil
            self.downloadMbps = nil
            self.uploadMbps = nil
            self.samples = []
            self.errorMessage = nil
        }

        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.runPingStage(run: currentRun, sess: sess)
        }
    }

    func stop() {
        runID += 1
        sampleTimer?.cancel()
        sampleTimer = nil
        lock.lock()
        let tasks = activeTasks
        activeTasks = []
        onPhaseComplete = nil
        lock.unlock()
        tasks.forEach { $0.cancel() }
        session?.invalidateAndCancel()
        session = nil
        DispatchQueue.main.async {
            if self.isRunning {
                self.phase = .idle
                self.progress = 0
                self.liveMbps = 0
            }
        }
    }

    // MARK: - Stage 1: Ping & Jitter (1 warmup + 4 timed RTT probes)

    private func runPingStage(run: Int, sess: URLSession) {
        guard let url = URL(string: "https://speed.cloudflare.com/__down?bytes=0") else { return }
        var rtts: [Double] = []

        for attempt in 0..<5 {
            guard run == runID else { return }
            let sem = DispatchSemaphore(value: 0)
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 5)
            req.httpMethod = "GET"
            let t0 = CFAbsoluteTimeGetCurrent()
            var ok = false
            let task = sess.dataTask(with: req) { _, resp, err in
                if err == nil, let http = resp as? HTTPURLResponse, (200...399).contains(http.statusCode) {
                    ok = true
                }
                sem.signal()
            }
            task.resume()
            _ = sem.wait(timeout: .now() + 5.5)
            let dtMs = (CFAbsoluteTimeGetCurrent() - t0) * 1000.0
            if ok && attempt > 0 { // Skip first TLS handshake warmup
                rtts.append(dtMs)
                let avg = rtts.reduce(0, +) / Double(rtts.count)
                let jit = Self.computeJitter(rtts)
                DispatchQueue.main.async {
                    guard run == self.runID else { return }
                    self.pingMs = avg
                    self.jitterMs = jit
                    self.progress = 0.05 + 0.15 * (Double(attempt) / 4.0)
                }
            }
        }

        guard run == runID else { return }
        if rtts.isEmpty {
            fail(run: run, message: "无法连接测速节点，请检查网络")
            return
        }
        runDownloadStage(run: run, sess: sess)
    }

    private static func computeJitter(_ vals: [Double]) -> Double {
        guard vals.count >= 2 else { return 0 }
        var sum = 0.0
        for i in 1..<vals.count {
            sum += abs(vals[i] - vals[i - 1])
        }
        return sum / Double(vals.count - 1)
    }

    // MARK: - Stage 2: Multi-Stream Download (3 x 10MB, max 6.0s)

    private func runDownloadStage(run: Int, sess: URLSession) {
        guard run == runID else { return }
        DispatchQueue.main.async {
            self.phase = .download
            self.liveMbps = 0
            self.samples = []
            self.progress = 0.22
        }

        let streams = 3
        let bytesPerStream = 10_000_000 // 10 MB per stream = 30 MB total
        beginByteStage(run: run, streams: streams, maxSec: 6.0, baseProgress: 0.22, progressSpan: 0.43) { [weak self] avgMbps in
            guard let self, run == self.runID else { return }
            DispatchQueue.main.async {
                self.downloadMbps = avgMbps
                self.liveMbps = avgMbps
            }
            self.runUploadStage(run: run, sess: sess)
        }

        for i in 0..<streams {
            guard let url = URL(string: "https://speed.cloudflare.com/__down?bytes=\(bytesPerStream)&r=\(run)-\(i)") else { continue }
            let req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
            let task = sess.dataTask(with: req)
            lock.lock()
            activeTasks.append(task)
            lock.unlock()
            task.resume()
        }
    }

    // MARK: - Stage 3: Multi-Stream Upload (2 x 4MB, max 5.5s)

    private func runUploadStage(run: Int, sess: URLSession) {
        guard run == runID else { return }
        DispatchQueue.main.async {
            self.phase = .upload
            self.liveMbps = 0
            self.samples = []
            self.progress = 0.65
        }

        let streams = 2
        let payload = Data(count: 4_000_000) // 4 MB in-memory buffer per stream (zero disk)
        beginByteStage(run: run, streams: streams, maxSec: 5.5, baseProgress: 0.65, progressSpan: 0.35) { [weak self] avgMbps in
            guard let self, run == self.runID else { return }
            self.session?.finishTasksAndInvalidate()
            self.session = nil
            DispatchQueue.main.async {
                self.uploadMbps = avgMbps
                self.liveMbps = avgMbps
                self.progress = 1.0
                self.phase = .done
            }
        }

        for i in 0..<streams {
            guard let url = URL(string: "https://speed.cloudflare.com/__up?r=\(run)-\(i)") else { continue }
            var req = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalAndRemoteCacheData, timeoutInterval: 10)
            req.httpMethod = "POST"
            req.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
            let task = sess.uploadTask(with: req, from: payload)
            lock.lock()
            activeTasks.append(task)
            lock.unlock()
            task.resume()
        }
    }

    private func beginByteStage(run: Int, streams: Int, maxSec: TimeInterval, baseProgress: Double, progressSpan: Double, completion: @escaping (Double) -> Void) {
        sampleTimer?.cancel()
        lock.lock()
        activeTasks = []
        phaseStart = Date()
        lastTickTime = Date()
        totalBytes = 0
        windowBytes = 0
        finishedCount = 0
        targetTasks = streams
        maxPhaseDuration = maxSec
        onPhaseComplete = completion
        lock.unlock()

        let timer = DispatchSource.makeTimerSource(queue: DispatchQueue.global(qos: .userInitiated))
        timer.schedule(deadline: .now() + 0.25, repeating: .milliseconds(220))
        timer.setEventHandler { [weak self] in
            guard let self, run == self.runID else {
                timer.cancel()
                return
            }
            let now = Date()
            self.lock.lock()
            let elapsed = now.timeIntervalSince(self.phaseStart)
            let dt = max(0.05, now.timeIntervalSince(self.lastTickTime))
            let wBytes = self.windowBytes
            let totBytes = self.totalBytes
            self.windowBytes = 0
            self.lastTickTime = now
            let limit = self.maxPhaseDuration
            self.lock.unlock()

            let instMbps = (Double(wBytes) * 8.0) / (dt * 1_000_000.0)
            let avgMbps = elapsed > 0.1 ? (Double(totBytes) * 8.0) / (elapsed * 1_000_000.0) : instMbps
            let displayMbps = instMbps > 0 ? (instMbps * 0.65 + avgMbps * 0.35) : avgMbps
            let frac = min(1.0, elapsed / limit)

            DispatchQueue.main.async {
                guard run == self.runID else { return }
                self.liveMbps = displayMbps
                self.progress = baseProgress + progressSpan * frac
                self.samples.append(SpeedSample(id: self.samples.count, mbps: displayMbps))
                if self.samples.count > 28 { self.samples.removeFirst() }
            }

            if elapsed >= limit {
                self.finishCurrentStage(run: run)
            }
        }
        self.sampleTimer = timer
        timer.resume()
    }

    private func finishCurrentStage(run: Int) {
        lock.lock()
        guard let cb = onPhaseComplete else {
            lock.unlock()
            return
        }
        onPhaseComplete = nil
        let elapsed = max(0.1, Date().timeIntervalSince(phaseStart))
        let avgMbps = (Double(totalBytes) * 8.0) / (elapsed * 1_000_000.0)
        let tasks = activeTasks
        activeTasks = []
        lock.unlock()

        sampleTimer?.cancel()
        sampleTimer = nil
        tasks.forEach { $0.cancel() }

        guard run == runID else { return }
        cb(avgMbps)
    }

    private func fail(run: Int, message: String) {
        sampleTimer?.cancel()
        sampleTimer = nil
        session?.invalidateAndCancel()
        session = nil
        DispatchQueue.main.async {
            guard run == self.runID else { return }
            self.phase = .failed
            self.errorMessage = message
            self.progress = 0
        }
    }

    // MARK: - URLSession Delegates (Real-Time Byte Streaming)

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let len = Int64(data.count)
        lock.lock()
        totalBytes += len
        windowBytes += len
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64, totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        lock.lock()
        totalBytes += bytesSent
        windowBytes += bytesSent
        lock.unlock()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        lock.lock()
        finishedCount += 1
        let allDone = finishedCount >= targetTasks && targetTasks > 0
        let curRun = runID
        lock.unlock()
        if allDone {
            finishCurrentStage(run: curRun)
        }
    }
}
