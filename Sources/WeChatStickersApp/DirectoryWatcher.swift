import Foundation
import CoreServices

/// Lightweight FSEvents watcher that coalesces bursts of changes into a single
/// debounced callback on the main queue. Used to refresh the sticker list while
/// the popover is open.
final class DirectoryWatcher {
    private var stream: FSEventStreamRef?
    private let queue = DispatchQueue(label: "com.caffrey.WeChatStickers.fsevents", qos: .utility)
    private var pendingWork: DispatchWorkItem?
    private var onChange: (() -> Void)?
    private let debounceInterval: TimeInterval

    init(debounceInterval: TimeInterval = 0.45) {
        self.debounceInterval = debounceInterval
    }

    deinit {
        stop()
    }

    func start(paths: [String], onChange: @escaping () -> Void) {
        stop()
        let existingPaths = paths.filter { FileManager.default.fileExists(atPath: $0) }
        guard !existingPaths.isEmpty else { return }
        self.onChange = onChange

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil,
            release: nil,
            copyDescription: nil
        )

        let callback: FSEventStreamCallback = { _, info, numEvents, eventPaths, _, _ in
            guard let info else { return }
            let watcher = Unmanaged<DirectoryWatcher>.fromOpaque(info).takeUnretainedValue()
            _ = numEvents
            _ = eventPaths
            watcher.scheduleNotification()
        }

        let flags = UInt32(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagIgnoreSelf)
        guard let newStream = FSEventStreamCreate(
            kCFAllocatorDefault,
            callback,
            &context,
            existingPaths as CFArray,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.3,
            flags
        ) else { return }

        FSEventStreamSetDispatchQueue(newStream, queue)
        FSEventStreamStart(newStream)
        self.stream = newStream
    }

    func stop() {
        pendingWork?.cancel()
        pendingWork = nil
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
            self.stream = nil
        }
        onChange = nil
    }

    private func scheduleNotification() {
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.pendingWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                self?.onChange?()
            }
            self.pendingWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + self.debounceInterval, execute: work)
        }
    }
}
