import UIKit

/// The live line to the server: what happens while the app is open comes over it at once — a new message, a
/// read mark, the other side typing. It carries no message text the app trusts: an event only says «look again»,
/// and what is shown is read and decrypted the usual way.
///
/// Closed in the background (the other side then sees «был(а) только что»), opened again in front; a lost line
/// is retried with growing pauses. The line alone never signs anyone out.
final class Live: NSObject, URLSessionWebSocketDelegate {
    enum Event {
        /// Connected and signed in: everything should be read afresh.
        case ready
        /// Something changed in a chat (a message, an edit, a read mark of ours).
        case chat(String?)
        /// The other side read up to a message.
        case read(chatId: String, userId: String, messageId: Int)
        /// Someone in a chat is doing something (`kind`: typing, voice, round, video, photo, file, voice-upload,
        /// round-upload), or stopped doing anything. Only the kind comes, never anything of the message.
        case typing(chatId: String, userId: String, on: Bool, kind: String)
    }

    private let server: Server
    private lazy var session = URLSession(configuration: .ephemeral, delegate: self, delegateQueue: .main)
    private var socket: URLSessionWebSocketTask?
    private var attempts = 0
    private var stopped = true
    private var lastReceive = Date()
    private var beat: Timer?
    private var reconnect: DispatchWorkItem?
    private var connectDeadline: DispatchWorkItem?
    /// Called on the main queue.
    var onEvent: ((Event) -> Void)?

    // People (Sources/People): who is in the line now and who was when — the server's `presence` items by the
    // person's id, as they come (PresenceWords words them). Main queue only.
    private(set) var presence: [String: [String: Any]] = [:]
    /// Posted on the main queue when `presence` changed: `object` is the person's id, or nil for everyone.
    static let presenceChanged = Notification.Name("invizent.presence")
    /// Posted on the main queue when friends or requests to be friends changed on the server.
    static let friendsChanged = Notification.Name("invizent.friends")

    init(server: Server) {
        self.server = server
        super.init()
        NotificationCenter.default.addObserver(self, selector: #selector(sleep), name: UIApplication.didEnterBackgroundNotification, object: nil)
        NotificationCenter.default.addObserver(self, selector: #selector(wake), name: UIApplication.willEnterForegroundNotification, object: nil)
        // Offline: the network came back — connect now instead of waiting out the pause (Sources/Offline/ServerPool.swift).
        NotificationCenter.default.addObserver(self, selector: #selector(networkBack), name: ServerPool.networkBack, object: nil)
    }

    @objc private func networkBack() {
        guard !stopped, !closed else { return }
        attempts = 0
        reconnect?.cancel()
        reconnect = nil
        if let task = socket {
            // A path change can leave an apparently open socket stranded. Check the actual connection.
            // Keep a healthy socket, including one carrying call signalling.
            task.sendPing { [weak self, weak task] error in
                guard error != nil else { return }
                DispatchQueue.main.async {
                    guard let self, let task else { return }
                    self.failed(task)
                }
            }
        } else { connect() }
    }

    /// Offline: the address the current line was opened to, and whether it ever opened.
    private var socketTarget = ""
    private var socketOpened = false

    deinit {
        NotificationCenter.default.removeObserver(self)
        beat?.invalidate()
        reconnect?.cancel()
        connectDeadline?.cancel()
        socket?.cancel(with: .goingAway, reason: nil)
    }

    func start() {
        stopped = false
        connect()
        beat?.invalidate()
        beat = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.tick() }
    }

    /// Closes the line for good (the account was signed out): it does not come back with the app.
    func stop() {
        closed = true
        sleep()
    }
    private var closed = false

    // Calls (Sources/Calls): whether the line is up — "connecting", "connected" or "offline" — told as
    // `Live.callEvent` when it changes; and the hold a live call puts on the line.
    private(set) var line = "offline" {
        didSet { if line != oldValue { NotificationCenter.default.post(name: Live.callEvent, object: nil, userInfo: ["event": ["type": "line"]]) } }
    }
    var heldByCall = false {
        didSet { if oldValue && !heldByCall && UIApplication.shared.applicationState == .background { sleep() } }
    }

    @objc private func wake() { if stopped && !closed { start() } }

    @objc private func sleep() {
        // Calls: a live call keeps the line open in the background (its signalling goes through it).
        if heldByCall && !closed { return }
        // The other side is told the person stopped (while the line is still up); said again once it is back.
        activity.pause()
        stopped = true
        line = "offline"
        beat?.invalidate()
        reconnect?.cancel(); reconnect = nil
        connectDeadline?.cancel(); connectDeadline = nil
        socket?.cancel(with: .goingAway, reason: nil)
        socket = nil
    }

    private func connect() {
        let target = server.endpoint
        guard !stopped, socket == nil, target.hasPrefix("https://"), let url = URL(string: "wss://" + String(target.dropFirst("https://".count)) + "/ws") else { return }
        reconnect?.cancel(); reconnect = nil
        let task = session.webSocketTask(with: url)
        socket = task
        socketTarget = target
        socketOpened = false
        line = "connecting"
        lastReceive = Date()
        task.resume()
        listen(task)
        // A TCP/TLS upgrade is not an authenticated live connection. Bound both stages.
        let deadline = DispatchWorkItem { [weak self, weak task] in
            guard let self, let task, self.socket === task, self.line != "connected" else { return }
            self.failed(task)
        }
        connectDeadline?.cancel()
        connectDeadline = deadline
        let tier = NetQuality.shared.tier
        let timeout: Double = tier == "slow" ? 40 : tier == "medium" ? 25 : 15
        DispatchQueue.main.asyncAfter(deadline: .now() + timeout, execute: deadline)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        guard webSocketTask === socket else { return }
        socketOpened = true
        guard let token = server.token else { return }
        // A session bound to this device sends its proof with the token; without one the server closes the line.
        var auth: [String: Any] = ["type": "auth", "token": token, "lean": true]
        if let proof = server.currentProof { auth["proof"] = proof }
        guard let frame = Core.text(auth) else { return }
        webSocketTask.send(.string(frame)) { [weak self, weak webSocketTask] error in
            guard error != nil else { return }
            DispatchQueue.main.async {
                guard let self, let webSocketTask else { return }
                self.failed(webSocketTask)
            }
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let task = task as? URLSessionWebSocketTask else { return }
        failed(task)
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
        failed(webSocketTask)
    }

    private func failed(_ task: URLSessionWebSocketTask) {
        guard task === socket else { return }
        socket = nil
        connectDeadline?.cancel(); connectDeadline = nil
        task.cancel(with: .goingAway, reason: nil)
        retry()
    }

    private func retry() {
        line = "offline"
        guard !stopped else { return }
        // Offline: the address could not be reached at all — the next one is tried at once instead of backing off.
        let target = socketTarget, opened = socketOpened
        if !opened, !target.isEmpty, server.endpoint == target { ServerPool.shared.reportFailure(target) }
        let moved = !opened && !target.isEmpty && server.endpoint != target
        let pause = moved ? 0.3 : min(pow(2, Double(attempts)), 15)
        if !moved { attempts += 1 }
        reconnect?.cancel()
        let next = DispatchWorkItem { [weak self] in self?.connect() }
        reconnect = next
        DispatchQueue.main.asyncAfter(deadline: .now() + pause, execute: next)
    }

    private func tick() {
        guard let socket else { if reconnect == nil { connect() }; return }
        // A line that has been silent for too long is taken down and opened again.
        if Date().timeIntervalSince(lastReceive) > 45 {
            failed(socket)
            return
        }
        socket.send(.string("{\"type\":\"ping\"}")) { _ in }
    }

    private func listen(_ task: URLSessionWebSocketTask) {
        task.receive { [weak self] result in
            DispatchQueue.main.async {
                guard let self, task === self.socket else { return }
                guard case .success(let message) = result else { self.failed(task); return }
                self.lastReceive = Date()
                if case .string(let text) = message, let data = Core.value(text) as? [String: Any], let type = data["type"] as? String { self.handle(type, data) }
                self.listen(task)
            }
        }
    }

    private func handle(_ type: String, _ data: [String: Any]) {
        // Call and room listeners must see the authenticated state before the ready event.
        if type == "ready" {
            connectDeadline?.cancel(); connectDeadline = nil
            attempts = 0
            line = "connected"
        }
        // Channels (Sources/Channels): events about communities go to that section as they come.
        if type == "ready" || type.hasPrefix("community") { NotificationCenter.default.post(name: Live.communityEvent, object: nil, userInfo: ["event": data]) }
        // Calls (Sources/Calls): a message may be a call's step; `call.reach` says how far an outgoing call got.
        if type == "ready" || type == "message" || type == "call.reach" { NotificationCenter.default.post(name: Live.callEvent, object: nil, userInfo: ["event": data]) }
        // Rooms (Sources/Rooms): the list of rooms (`room.*`), the voice of the room this phone is in (`voice.*`),
        // and the server's refusal of what was asked of it over the line (`error`).
        if type == "ready" || type == "error" || type.hasPrefix("room.") || type.hasPrefix("voice.") || type.hasPrefix("sfu.") { NotificationCenter.default.post(name: Live.roomEvent, object: nil, userInfo: ["event": data]) } // ScreenShare: `sfu.*` (the SFU's replies) too
        // Stories (Sources/Stories): somebody's stories or posts changed, or a story of this account was watched.
        if type == "ready" || type.hasPrefix("story") { NotificationCenter.default.post(name: Live.storyEvent, object: nil, userInfo: ["event": data]) }
        // Composer: the list of scheduled messages changed on the server (Sources/Composer/ScheduledStore.swift).
        if type == "ready" || type == "scheduled" { NotificationCenter.default.post(name: Live.scheduledEvent, object: nil, userInfo: ["event": data]) }
        // Security: a sign-in from another device, a recovery request (Security/AccountNotices.swift).
        if type == "session.new" || type.hasPrefix("recovery.") { NotificationCenter.default.post(name: Live.securityEvent, object: nil, userInfo: ["event": data]) }
        // Old chats on a new device: a request, a copy ready, the backup changed (Security/HistoryTransfer.swift).
        if type.hasPrefix("history.") { NotificationCenter.default.post(name: HistoryTransfer.event, object: nil, userInfo: ["event": data]) }
        switch type {
        case "ready":
            activity.resume()
            onEvent?(.ready)
        case "message":
            onEvent?(.chat((data["message"] as? [String: Any])?["chatId"] as? String))
        case "chat":
            onEvent?(.chat((data["chat"] as? [String: Any])?["id"] as? String))
        case "chat.deleted", "e2ee.devices", "profile":
            onEvent?(.chat(nil))
        case "read":
            if let chatId = data["chatId"] as? String, let userId = data["userId"] as? String, let id = (data["messageId"] as? NSNumber)?.intValue { onEvent?(.read(chatId: chatId, userId: userId, messageId: id)) }
        case "typing":
            if let chatId = data["chatId"] as? String, let userId = data["userId"] as? String { onEvent?(.typing(chatId: chatId, userId: userId, on: data["isTyping"] as? Bool ?? false, kind: data["kind"] as? String ?? "typing")) }
        // People (Sources/People): presence and friends.
        case "presence.snapshot":
            var all: [String: [String: Any]] = [:]
            for item in data["items"] as? [[String: Any]] ?? [] {
                if let id = item["userId"] as? String { all[id] = item }
            }
            presence = all
            NotificationCenter.default.post(name: Live.presenceChanged, object: nil)
        case "presence":
            if let item = data["presence"] as? [String: Any], let id = item["userId"] as? String {
                presence[id] = item
                NotificationCenter.default.post(name: Live.presenceChanged, object: id)
            }
        case "friends":
            NotificationCenter.default.post(name: Live.friendsChanged, object: nil)
        default:
            break
        }
    }

    /// Rooms (Sources/Rooms): sends one frame of the room's voice signalling (`voice.join`, `voice.signal`, …).
    /// False when the line is down: nothing was sent.
    func send(_ frame: [String: Any]) -> Bool {
        guard line == "connected", let socket, let text = Core.text(frame) else { return false }
        socket.send(.string(text)) { _ in }
        return true
    }

    /// Tells the other side what the person is doing in a chat (`kind`), or that they stopped doing anything (`on`
    /// false). `progress`: an upload's percent. Screens go through `activity`, which repeats it while it lasts.
    func typing(chatId: String, on: Bool, kind: String = "typing", progress: Int? = nil) {
        var frame: [String: Any] = ["type": "typing", "chatId": chatId, "isTyping": on]
        if on {
            frame["kind"] = kind
            if let progress { frame["progress"] = max(0, min(100, progress)) }
        }
        guard let text = Core.text(frame) else { return }
        socket?.send(.string(text)) { _ in }
    }

    /// What the person is doing in each chat, said and repeated over this line (Sources/Net/ActivitySend.swift).
    /// Composer: «Показывать «печатает…»» off — the other side is told nothing (DevicePreferences `sendTyping`).
    private(set) lazy var activity = ActivitySend(
        tell: { [weak self] chatId, on, kind, progress in self?.typing(chatId: chatId, on: on, kind: kind, progress: progress) },
        allowed: { DevicePreferences.flag("sendTyping") ?? true })
}
