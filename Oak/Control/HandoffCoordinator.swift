import Foundation
import UserNotifications
#if os(iOS)
import UIKit
#else
import AppKit
#endif

/// Temporarily gives the page to the user, waits for a condition, then takes control back (#10).
@MainActor
final class HandoffCoordinator {
    enum Status: String, Sendable { case ok, userDone = "user_done", timeout, cancelled }

    struct Result: Sendable, Equatable {
        var status: Status
        var url: String
        var title: String
        var matchedCondition: String?

        /// Never includes anything the user typed.
        var json: JSONValue {
            var o: [String: JSONValue] = ["status": .string(status.rawValue), "url": .string(url), "title": .string(title)]
            o["matched_condition"] = matchedCondition.map(JSONValue.string) ?? .null
            return .object(o)
        }
    }

    unowned let browser: BrowserEngine
    unowned let arbiter: ControlArbiter
    /// Toggles the "waiting for you" status in the session.
    var onWaitingChanged: ((Bool) -> Void)?
    private var observers: [NSObjectProtocol] = []

    init(browser: BrowserEngine, arbiter: ControlArbiter) {
        self.browser = browser
        self.arbiter = arbiter
    }

    /// Hands control to the user until a condition holds, they tap Done, or the timeout passes.
    /// Throws `CancellationError` when the task is cancelled (Cancel task / Stop).
    func handoff(reason: String, until conditions: [WaitCondition], timeout: Double) async throws -> Result {
        let once = ResumeOnce<(Status, String?)>()
        arbiter.beginHandoff(reason: reason)
        onWaitingChanged?(true)
        arbiter.onHandoffDone = { once.resume(.success((.userDone, nil))) }
        #if !DEBUG || !ATELIER_SCREENSHOTS
        notifyIfInBackground(reason: reason)
        #endif
        let waiter = Task { @MainActor [browser] in
            switch await browser.waitFor(conditions, timeout: timeout) {
            case .matched(let c): once.resume(.success((.ok, c.summary)))
            case .timedOut: once.resume(.success((.timeout, nil)))
            }
        }
        defer {
            waiter.cancel()
            arbiter.onHandoffDone = nil
            #if !DEBUG || !ATELIER_SCREENSHOTS
            stopObservingBackground()
            #endif
            onWaitingChanged?(false)
        }
        let (status, matched) = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { once.install($0) }
        } onCancel: {
            once.resume(.failure(CancellationError()))
        }
        // Take control back, then let the page settle.
        arbiter.endHandoff()
        try? await Task.sleep(for: .milliseconds(300))
        if browser.isLoading { _ = await browser.waitFor([.navigationFinished], timeout: 10) }
        return Result(status: status, url: browser.url?.absoluteString ?? "", title: browser.title, matchedCondition: matched)
    }

    // MARK: Background notification

    private func notifyIfInBackground(reason: String) {
        let center = UNUserNotificationCenter.current()
        center.requestAuthorization(options: [.alert, .sound]) { _, _ in }
        #if os(iOS)
        let name = UIApplication.didEnterBackgroundNotification
        #else
        let name = NSApplication.didResignActiveNotification
        #endif
        observers.append(NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
            let content = UNMutableNotificationContent()
            content.title = String(localized: "Oak is waiting for you")
            content.body = reason
            content.sound = .default
            center.add(UNNotificationRequest(identifier: "oak.handoff", content: content, trigger: nil))
        })
    }

    private func stopObservingBackground() {
        observers.forEach(NotificationCenter.default.removeObserver)
        observers = []
        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: ["oak.handoff"])
    }
}

/// `request_user_action` (#10).
@MainActor
enum HandoffTools {
    static let requestUserAction = ClosureTool(ToolSpec(
        name: "request_user_action",
        description: "Temporarily hand the page to the user for something only they can do (passkey, security key, 2FA approval, CAPTCHA, file picker, or a site that ignores simulated input). Give a short reason and at least one condition that means they're done. You get control back automatically.",
        inputSchema: .object(properties: [
            .init("reason", .string(description: "Shown to the user, e.g. 'Sign in with your passkey'")),
            .init("until", WaitCondition.schema),
            .init("timeout_s", .integer(description: "Default 300", minimum: 30, maximum: 900), required: false),
        ]),
        requiresPageLock: true)) { input, c in
        try await run(input, c)
    }

    private static func run(_ input: JSONValue, _ c: ToolContext) async throws -> ToolResult {
        guard let app = c.app else { throw InputError.failed("No app") }
        let conditions = WaitCondition.parse(input["until"])
        guard !conditions.isEmpty else { throw InputError.failed("Give at least one 'until' condition") }
        let timeout = Double(min(max(input.int("timeout_s") ?? 300, 30), 900))
        let reason = try input.requiredString("reason")
        app.session.transcript.append(.handoff(String(localized: "Your turn: \(reason)")))
        let result = try await app.handoff.handoff(reason: reason, until: conditions, timeout: timeout)
        app.session.transcript.append(.handoff(String(localized: "Control returned (\(result.status.rawValue)).")))
        return ToolResult(callID: "", content: [.text(result.json.jsonString)], isError: result.status == .timeout)
    }
}
