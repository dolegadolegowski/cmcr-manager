import Foundation

/// Standard input of a process that stays open after launch: the caller writes when it decides – a reply to a line the
/// command printed, a measured upload – and ends it with `finish()` (the command then sees EOF). Used by the speed test
/// (SpeedTest.swift), whose ping-pong and upload need to be timed from the moment they are sent; `ProcessRunner.run`
/// without a channel writes its fixed `stdin` data and closes the pipe as it always did.
///
/// Every write runs on one serial queue, so data goes out in the order it was sent; the initial data given to `attach`
/// (the password line of SSH.run) goes first. Each launch attempt (`SSH.run` may retry before the command started)
/// attaches a new pipe: what was sent for an earlier attempt and not written yet is dropped. The pipe is closed by
/// `finish()`, or when the process ends (`detach`), whichever comes first; a process that stopped reading makes the
/// write fail (EPIPE, never SIGPIPE: ProcessRunner sets F_SETNOSIGPIPE) and the rest of that attempt's data is dropped.
public final class StdinChannel: @unchecked Sendable {
    private let lock = NSLock()
    private let queue = DispatchQueue(label: "cmcr.stdin-channel")
    /// Attempt whose pipe is current; data sent for another one is dropped.
    private var generation = 0
    /// Only touched on `queue`.
    private var fd: Int32 = -1
    private var fdGeneration = -1
    private var written = 0

    public init() {}

    /// Bytes written to the current attempt's pipe so far.
    public var bytesWritten: Int { lock.withLock { written } }

    /// Takes over `fd` (the write end of the child's stdin) for a new attempt: `initial` is written first. Returns the
    /// attempt's token for `detach`.
    @discardableResult
    func attach(_ newFD: Int32, initial: Data?) -> Int {
        let token: Int = lock.withLock {
            generation += 1
            written = 0
            return generation
        }
        queue.async {
            if self.fd >= 0 { close(self.fd) }
            self.fd = newFD
            self.fdGeneration = token
            if let initial, !initial.isEmpty { _ = self.write(initial, token: token, counted: false) }
        }
        return token
    }

    /// The process of attempt `token` ended: its pipe is closed unless `finish()` closed it already.
    func detach(_ token: Int) {
        queue.async {
            guard self.fdGeneration == token, self.fd >= 0 else { return }
            close(self.fd)
            self.fd = -1
        }
    }

    /// Writes `data` after everything sent before.
    public func send(_ data: Data) {
        let token = currentToken
        queue.async { _ = self.write(data, token: token, counted: true) }
    }

    /// Writes `total` bytes made of `block` repeated (the last copy cut short), then calls `done` with the bytes written
    /// (fewer when the process stopped reading). `done` runs on the channel's queue.
    public func sendRepeating(_ block: Data, total: Int, done: (@Sendable (Int) -> Void)? = nil) {
        let token = currentToken
        queue.async {
            var left = max(0, total)
            var sent = 0
            while left > 0, !block.isEmpty {
                let part = left >= block.count ? block : block.prefix(left)
                let n = self.write(part, token: token, counted: true)
                sent += n
                if n < part.count { break }
                left -= n
            }
            done?(sent)
        }
    }

    /// Ends the input: the command reads EOF once everything sent before is written.
    public func finish() {
        let token = currentToken
        queue.async {
            guard self.fdGeneration == token, self.fd >= 0 else { return }
            close(self.fd)
            self.fd = -1
        }
    }

    private var currentToken: Int { lock.withLock { generation } }

    /// Runs on `queue`. Returns the bytes written; stops at the first error (EPIPE: the reader is gone).
    private func write(_ data: Data, token: Int, counted: Bool) -> Int {
        guard fdGeneration == token, fd >= 0, currentToken == token else { return 0 }
        let target = fd
        var offset = 0
        data.withUnsafeBytes { (buf: UnsafeRawBufferPointer) in
            guard let base = buf.baseAddress else { return }
            while offset < buf.count {
                let n = Darwin.write(target, base + offset, buf.count - offset)
                if n > 0 { offset += n } else if n < 0 && errno == EINTR { continue } else { break }
            }
        }
        if counted { lock.withLock { if generation == token { written += offset } } }
        return offset
    }
}
