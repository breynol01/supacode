#if canImport(WatchConnectivity)
  import Foundation
  import SupacodeRemoteKit
  import WatchConnectivity

  /// Fork (watch app, issue #74 phase 2): `WatchRelayClient` over
  /// WatchConnectivity, the same code on the phone and on the watch. Each app
  /// registers `client` as the live value. Not built for the Mac.
  public final class WatchConnectivityRelay: NSObject, WCSessionDelegate, @unchecked Sendable {
    public static let shared = WatchConnectivityRelay()

    public static let client = WatchRelayClient(
      isAvailable: { await shared.isAvailable() },
      messages: { shared.messages() },
      send: { await shared.send($0) }
    )

    private let lock = NSLock()
    private var continuations: [UUID: AsyncStream<RemoteWatchMessage>.Continuation] = [:]
    private var isActivating = false
    private var didFinishActivating = false
    private var activationWaiters: [CheckedContinuation<Void, Never>] = []

    /// Starts the session. Safe to call again; the first reader does it.
    public func activate() {
      guard WCSession.isSupported() else { return }
      let shouldActivate = lock.withLock {
        defer { isActivating = true }
        return !isActivating
      }
      guard shouldActivate else { return }
      WCSession.default.delegate = self
      WCSession.default.activate()
    }

    /// Activation is asynchronous: a message sent right at launch waits for it.
    private func activated() async -> Bool {
      guard WCSession.isSupported() else { return false }
      activate()
      await withCheckedContinuation { continuation in
        let isDone = lock.withLock {
          if !didFinishActivating { activationWaiters.append(continuation) }
          return didFinishActivating
        }
        if isDone { continuation.resume() }
      }
      return WCSession.default.activationState == .activated
    }

    func isAvailable() async -> Bool {
      guard await activated() else { return false }
      let session = WCSession.default
      #if os(iOS)
        return session.isPaired && session.isWatchAppInstalled
      #else
        return session.isCompanionAppInstalled
      #endif
    }

    func messages() -> AsyncStream<RemoteWatchMessage> {
      activate()
      return AsyncStream { continuation in
        let id = UUID()
        lock.withLock { continuations[id] = continuation }
        continuation.onTermination = { [weak self] _ in
          guard let self else { return }
          _ = self.lock.withLock { self.continuations.removeValue(forKey: id) }
        }
        // The list the phone published while this side was not running.
        if WCSession.isSupported(),
          let message = RemoteWatchMessage(dictionary: WCSession.default.receivedApplicationContext)
        {
          continuation.yield(message)
        }
      }
    }

    func send(_ message: RemoteWatchMessage) async -> Bool {
      guard await activated() else { return false }
      let session = WCSession.default
      let dictionary = message.dictionary
      var isKept = false
      // The list is state, not an event: the newest one also waits for a
      // watch that is not listening right now.
      if case .prompts = message {
        isKept = (try? session.updateApplicationContext(dictionary)) != nil
      }
      guard session.isReachable else { return isKept }
      // No reply handler: answers come back as messages of their own.
      session.sendMessage(dictionary, replyHandler: nil, errorHandler: nil)
      return true
    }

    private func deliver(_ dictionary: [String: Any]) {
      guard let message = RemoteWatchMessage(dictionary: dictionary) else { return }
      let listeners = lock.withLock { Array(continuations.values) }
      for listener in listeners { listener.yield(message) }
    }

    // MARK: WCSessionDelegate.

    public func session(
      _ session: WCSession,
      activationDidCompleteWith activationState: WCSessionActivationState,
      error: (any Error)?
    ) {
      let waiters = lock.withLock {
        didFinishActivating = true
        defer { activationWaiters = [] }
        return activationWaiters
      }
      for waiter in waiters { waiter.resume() }
    }

    public func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
      deliver(message)
    }

    public func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
      deliver(applicationContext)
    }

    #if os(iOS)
      public func sessionDidBecomeInactive(_ session: WCSession) {}

      // A new watch was paired: the session must be started again for it.
      public func sessionDidDeactivate(_ session: WCSession) {
        lock.withLock { didFinishActivating = false }
        session.activate()
      }
    #endif
  }
#endif
