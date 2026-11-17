import Foundation
import Synchronization

nonisolated struct TimeoutError: Error, LocalizedError, Equatable {
    let seconds: Double
    var errorDescription: String? { "Timed out after \(seconds)s" }
}

/// Resumes a continuation exactly once, from whichever racer finishes first. A result that
/// arrives before the continuation is installed is delivered as soon as it is.
nonisolated final class ResumeOnce<T: Sendable>: Sendable {
    private enum State {
        case waiting
        case installed(CheckedContinuation<T, any Error>)
        case early(Result<T, any Error>)
        case done
    }

    private let state = Mutex<State>(.waiting)

    func install(_ continuation: CheckedContinuation<T, any Error>) {
        let early: Result<T, any Error>? = state.withLock { s in
            switch s {
            case .waiting: s = .installed(continuation); return nil
            case .early(let r): s = .done; return r
            case .installed, .done: return nil
            }
        }
        if let early { continuation.resume(with: early) }
    }

    func resume(_ result: Result<T, any Error>) {
        let target: CheckedContinuation<T, any Error>? = state.withLock { s in
            switch s {
            case .waiting: s = .early(result); return nil
            case .installed(let c): s = .done; return c
            case .early, .done: return nil
            }
        }
        target?.resume(with: result)
    }
}

/// A handle that can abort an in-flight `withTimeout` call with an error.
nonisolated final class AbortHandle: Sendable {
    private let action = Mutex<(@Sendable (any Error) -> Void)?>(nil)
    private let pending = Mutex<(any Error)?>(nil)

    func abort(_ error: any Error) {
        if let a = action.withLock({ $0 }) { a(error) } else { pending.withLock { $0 = error } }
    }

    fileprivate func bind(_ a: @escaping @Sendable (any Error) -> Void) {
        action.withLock { $0 = a }
        if let e = pending.withLock({ p in defer { p = nil }; return p }) { a(e) }
    }
}

/// Runs `operation`, throwing `TimeoutError` if it doesn't finish within `seconds`. Returns as
/// soon as the deadline passes even if the operation ignores cancellation (it is cancelled and
/// left to finish in the background). `abort` can end the wait early with another error.
nonisolated func withTimeout<T: Sendable>(_ seconds: Double, abort: AbortHandle? = nil,
                                          operation: @escaping @Sendable () async throws -> T) async throws -> T {
    let once = ResumeOnce<T>()
    let work = Task { try await operation() }
    let timer = Task {
        try? await Task.sleep(for: .seconds(seconds))
        if !Task.isCancelled {
            once.resume(.failure(TimeoutError(seconds: seconds)))
            work.cancel()
        }
    }
    abort?.bind { error in
        once.resume(.failure(error))
        work.cancel()
    }
    Task {
        let result = await work.result
        once.resume(result)
        timer.cancel()
    }
    return try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { once.install($0) }
    } onCancel: {
        work.cancel()
        timer.cancel()
        once.resume(.failure(CancellationError()))
    }
}
