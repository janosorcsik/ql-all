import CoreGraphics
import Foundation
import OSLog
import QuickLookThumbnailing

/// Base class for every ql-all thumbnail extension; each `.appex` subclass
/// only overrides `group` and `makeRenderer()`.
///
/// Never claim `public.data` in a thumbnail extension's `QLSupportedContentTypes`:
/// it would beat the system generators and replace half of Finder's icons.
open class ThumbnailHostProvider: QLThumbnailProvider {

    /// Used for logging only.
    open class var group: PreviewGroup {
        fatalError("ThumbnailHostProvider subclass must override `group`")
    }

    open func makeRenderer() -> any ThumbnailRenderer {
        fatalError("ThumbnailHostProvider subclass must override `makeRenderer()`")
    }

    /// Renderers block inside their `async` plan (FFmpeg, MOBI decompression);
    /// a bounded queue keeps Swift's cooperative pool free.
    private static let executor = BoundedTaskExecutor(
        label: "dev.local.qlall.thumbnail",
        width: concurrentRenders(
            performanceCores: ProcessInfo.processInfo.performanceCoreCount,
            memoryBytes: ProcessInfo.processInfo.physicalMemory
        )
    )

    /// One per performance core, at most eight, at most one per 2 GB of memory, at least two.
    static func concurrentRenders(performanceCores: Int, memoryBytes: UInt64) -> Int {
        let byMemory = Int(clamping: memoryBytes / (2 << 30))
        return max(2, min(8, performanceCores, byMemory))
    }

    open override func provideThumbnail(
        for request: QLFileThumbnailRequest,
        _ handler: @escaping (QLThumbnailReply?, Error?) -> Void
    ) {
        let log = QLAllLog.thumbnail(Self.group)
        let url = request.fileURL
        let started = ContinuousClock.now

        log.debug("""
            thumbnail \(url.lastPathComponent, privacy: .public) \
            max \(Int(request.maximumSize.width))x\(Int(request.maximumSize.height)) \
            @\(request.scale)x
            """)

        let renderer = makeRenderer()
        let maximumSize = request.maximumSize
        let scale = request.scale
        // Not `@Sendable`, but documented as callable later from another queue.
        nonisolated(unsafe) let complete = handler

        Task(executorPreference: Self.executor) {
            do {
                let plan = try await renderer.plan(
                    url: url,
                    maximumSize: maximumSize,
                    scale: scale
                )
                let reply = QLThumbnailReply(contextSize: plan.contextSize) { context in
                    // The CTM arrives at identity; see `ThumbnailCanvas.normalize`.
                    let applied = ThumbnailCanvas.normalize(context, logicalSize: plan.contextSize)
                    log.debug("""
                        context \(context.width)x\(context.height) px, \
                        normalise x\(applied, privacy: .public)
                        """)
                    return plan.draw(context)
                }
                log.info("""
                    drew \(url.lastPathComponent, privacy: .public) \
                    at \(Int(plan.contextSize.width))x\(Int(plan.contextSize.height)) \
                    in \(started.duration(to: .now).milliseconds, privacy: .public) ms
                    """)
                complete(reply, nil)
            } catch {
                // Reporting the error lets the system fall back to the generic icon.
                log.error("""
                    failed \(url.lastPathComponent, privacy: .public): \
                    \(error.localizedDescription, privacy: .public)
                    """)
                complete(nil, error)
            }
        }
    }
}

/// A fixed-width task executor for work that blocks its thread.
final class BoundedTaskExecutor: TaskExecutor, @unchecked Sendable {
    private let queue: OperationQueue

    init(label: String, width: Int) {
        queue = OperationQueue()
        queue.name = label
        queue.qualityOfService = .userInitiated
        queue.maxConcurrentOperationCount = width
    }

    func enqueue(_ job: consuming ExecutorJob) {
        let job = UnownedJob(job)
        let executor = asUnownedTaskExecutor()
        queue.addOperation { job.runSynchronously(on: executor) }
    }
}

extension ProcessInfo {
    /// Logical CPUs on the performance cluster; 4 when the kernel won't say.
    public var performanceCoreCount: Int {
        var count: Int32 = 0
        var size = MemoryLayout<Int32>.size
        guard sysctlbyname("hw.perflevel0.logicalcpu", &count, &size, nil, 0) == 0, count > 0 else { return 4 }
        return Int(count)
    }
}
