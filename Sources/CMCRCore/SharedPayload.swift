import Foundation

/// A file used by every job of a batch and of its retries – an archive of local files, or something fetched to this Mac
/// once (OnceDownload, LMStudioShare): made on first use, made again when a retry needs it after cleanup, and deleted
/// once its batch finished and no job uses it.
public final class SharedPayload: @unchecked Sendable {
    /// Makes the file; the handle stops it, the progress goes to every job that waits for it.
    public typealias Builder = @Sendable (ProcessHandle, @escaping TransferHandler) async -> Result<URL, Error>

    /// Jobs that wait for the archive and want to show the packing („Pakowanie… 1,2 GB”); one tar serves them all.
    private final class PackingListeners: @unchecked Sendable {
        private let lock = NSLock()
        private var handlers: [UUID: TransferHandler] = [:]
        func add(_ h: @escaping TransferHandler) -> UUID {
            let id = UUID()
            lock.withLock { handlers[id] = h }
            return id
        }
        func remove(_ id: UUID) { lock.withLock { _ = handlers.removeValue(forKey: id) } }
        func send(_ p: TransferProgress) { lock.withLock { Array(handlers.values) }.forEach { $0(p) } }
    }

    private actor Store {
        let build: Builder
        let packing: PackingListeners
        var file: URL?
        var building: Task<Result<URL, PayloadFailure>, Never>?
        /// Stops tar once every job waiting for the archive was interrupted (AUDIT WSP-04).
        var buildHandle = ProcessHandle()
        /// Jobs waiting for the archive being packed, with their handles (nil: cannot be interrupted).
        var waiters: [UUID: ProcessHandle?] = [:]
        var users = 0
        var discardWhenIdle = false

        init(_ build: @escaping Builder, packing: PackingListeners) {
            self.build = build
            self.packing = packing
        }

        func acquire(_ handle: ProcessHandle?) async -> Result<URL, PayloadFailure> {
            users += 1
            discardWhenIdle = false
            if let file, FileManager.default.fileExists(atPath: file.path) { return .success(file) }
            let id = UUID()
            waiters[id] = handle
            defer { waiters[id] = nil }
            if let building { return await building.value }
            let build = self.build
            if buildHandle.isCancelled { buildHandle = ProcessHandle() }
            let packing = buildHandle
            let listeners = self.packing
            let task = Task { () -> Result<URL, PayloadFailure> in
                switch await build(packing, { listeners.send($0) }) {
                case .success(let url): return .success(url)
                case .failure(let error): return .failure(PayloadFailure(message: error.localizedDescription))
                }
            }
            building = task
            let result = await task.value
            building = nil
            if case .success(let url) = result { file = url }
            return result
        }

        /// A job was interrupted: when every job still waiting for the archive is, packing stops.
        func waiterCancelled() {
            guard building != nil, !waiters.isEmpty, waiters.values.allSatisfy({ $0?.isCancelled == true }) else { return }
            buildHandle.cancel()
        }

        func release() {
            users = max(0, users - 1)
            if users == 0 && discardWhenIdle { removeFile() }
        }

        func discard() {
            discardWhenIdle = true
            if users == 0 { removeFile() }
        }

        private func removeFile() {
            if let file { PrivateTemp.discard(file) }
            file = nil
            discardWhenIdle = false
        }
    }

    struct PayloadFailure: Error { let message: String }

    private let store: Store
    private let packing = PackingListeners()
    /// Set once in `init(fetchOnce:)`.
    private var forget: @Sendable () -> Void = {}

    public init(build: @escaping Builder) { store = Store(build, packing: packing) }

    public convenience init(_ items: [URL]) {
        self.init { handle, progress in await Payload.make(items, handle: handle, onProgress: progress) }
    }

    /// Like `init(build:)`, but a failed fetch is not repeated for the Macs still waiting for their turn (each would
    /// download gigabytes only to fail the same way): they get its reason, until `discard` ends the batch.
    public convenience init(fetchOnce build: @escaping Builder) {
        let failed = Locked<Error?>(nil)
        self.init { handle, progress in
            if let error = failed.withValue({ $0 }) { return .failure(error) }
            let result = await build(handle, progress)
            if case .failure(let error) = result, !handle.isCancelled { failed.withValue { $0 = error } }
            return result
        }
        forget = { failed.withValue { $0 = nil } }
    }

    /// The archive for one job; an interrupted job does not wait for the packing to finish. `onPacking` follows
    /// the packing while this job waits for it.
    @MainActor
    private func acquire(for handle: ProcessHandle?, onPacking: TransferHandler?) async -> Result<URL, PayloadFailure> {
        let store = self.store
        let token = handle?.addCancelAction { await store.waiterCancelled() }
        let listener = onPacking.map { packing.add($0) }
        let result = await store.acquire(handle)
        if let listener { packing.remove(listener) }
        if let token { handle?.removeCancelAction(token) }
        return result
    }

    @MainActor
    public func use(handle: ProcessHandle? = nil, onPacking: TransferHandler? = nil,
             _ body: @MainActor (URL) async -> CommandResult) async -> CommandResult {
        let acquired = await acquire(for: handle, onPacking: onPacking)
        if handle?.isCancelled == true {
            await store.release()
            return .cancelledResult
        }
        switch acquired {
        case .failure(let failure):
            await store.release()
            return .failure(failure.message)
        case .success(let url):
            let result = await body(url)
            await store.release()
            return result
        }
    }

    /// Like `use`, but a packing failure does not stop the job: `body` gets nil and the reason (a lesson then
    /// skips only its materials step and still wakes the Mac, opens apps and greets).
    @MainActor
    public func useIfAvailable(handle: ProcessHandle? = nil, onPacking: TransferHandler? = nil,
                        _ body: @MainActor (URL?, String?) async -> CommandResult) async -> CommandResult {
        let acquired = await acquire(for: handle, onPacking: onPacking)
        if handle?.isCancelled == true {
            await store.release()
            return .cancelledResult
        }
        switch acquired {
        case .failure(let failure):
            await store.release()
            return await body(nil, failure.message)
        case .success(let url):
            let result = await body(url, nil)
            await store.release()
            return result
        }
    }

    public func discard() {
        forget()
        Task { await store.discard() }
    }

    /// `discard` that returns once the file is gone (cmcrctl, before it ends).
    public func discardNow() async {
        forget()
        await store.discard()
    }
}
