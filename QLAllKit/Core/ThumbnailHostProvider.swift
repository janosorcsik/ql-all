import CoreGraphics
import Foundation
import OSLog
import QuickLookThumbnailing

/// Base class for every ql-all **thumbnail** extension.
///
/// Each `.appex` is again a shim:
///
/// ```swift
/// import QLAllKit
///
/// final class ThumbnailProvider: ThumbnailHostProvider {
///     override class var group: PreviewGroup { .nfo }
///     override func makeRenderer() -> any ThumbnailRenderer { NFOThumbnailRenderer() }
/// }
/// ```
///
/// ## Why this exists at all
///
/// Thumbnails are the feature the existing plugins do not have. Only three
/// groups ship one — NFO, Video and MOBI — because for the rest an icon-sized
/// rendering says nothing, or Apple already draws it (EPUB covers).
///
/// ## Hard constraint
///
/// Never claim `public.data` in a thumbnail extension's `QLSupportedContentTypes`.
/// It would win against the system generators for app bundles, images and PDFs and
/// replace half of Finder's icons with ours.
open class ThumbnailHostProvider: QLThumbnailProvider {

    // MARK: Subclass contract

    /// Which group this extension serves. Used for logging only.
    open class var group: PreviewGroup {
        fatalError("ThumbnailHostProvider subclass must override `group`")
    }

    /// Creates the renderer for this request.
    open func makeRenderer() -> any ThumbnailRenderer {
        fatalError("ThumbnailHostProvider subclass must override `makeRenderer()`")
    }

    /// Where every request's parse and decode runs.
    ///
    /// Renderers do synchronous work — FFmpeg seek-and-decode, MOBI
    /// decompression — inside their `async` plan. On the default executor that
    /// blocks Swift's cooperative pool, which has one thread per core, and a
    /// Finder window full of videos can take every one of them. A bounded
    /// queue of its own keeps the pool free and caps how many tiles decode
    /// at once.
    private static let executor = BoundedTaskExecutor(
        label: "dev.local.qlall.thumbnail",
        width: concurrentRenders(
            performanceCores: ProcessInfo.processInfo.performanceCoreCount,
            memoryBytes: ProcessInfo.processInfo.physicalMemory
        )
    )

    /// How many tiles may decode at once: one per performance core, at most
    /// eight, and no more than one per 2 GB of memory, since a 4K frame and
    /// its decoder take real memory per tile. Never fewer than two.
    static func concurrentRenders(performanceCores: Int, memoryBytes: UInt64) -> Int {
        let byMemory = Int(clamping: memoryBytes / (2 << 30))
        return max(2, min(8, performanceCores, byMemory))
    }

    // MARK: QLThumbnailProvider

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

        // `provideThumbnail` may return before `handler` fires — the documented
        // contract explicitly allows the reply to arrive asynchronously.
        let renderer = makeRenderer()
        let maximumSize = request.maximumSize
        let scale = request.scale
        // The ObjC completion handler is not `@Sendable`, but QuickLookThumbnailing
        // documents that it may be called after `provideThumbnail` returns and from
        // another queue. Calling it exactly once, from one task, is safe.
        nonisolated(unsafe) let complete = handler

        Task(executorPreference: Self.executor) {
            do {
                let plan = try await renderer.plan(
                    url: url,
                    maximumSize: maximumSize,
                    scale: scale
                )
                let reply = QLThumbnailReply(contextSize: plan.contextSize) { context in
                    // The tile's backing bitmap is `contextSize * scale` pixels but the
                    // CTM arrives at identity, so without this every renderer would
                    // paint only the bottom-left quarter at @2x. See the discussion on
                    // `ThumbnailCanvas.normalize`.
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

/// A task executor backed by an `OperationQueue` of fixed width, for work
/// that blocks its thread.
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
