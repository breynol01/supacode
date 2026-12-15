import Sharing
import SupacodeRemoteKit
import SupacodeUI
import SwiftUI
import UIKit

/// Fork (email drafts): where the phone opens a Claude panel draft. A device
/// preference (Settings → Email Drafts, or a row's "Open In" menu).
enum EmailDraftOpenTarget: String, CaseIterable, Identifiable, Sendable {
  /// The Gmail app: Gmail's own link, which the app claims when installed.
  case gmail
  /// A Safari sheet inside Supacode Remote.
  case inApp
  /// Safari itself, never the Gmail app.
  case safari

  var id: String { rawValue }

  var title: String {
    switch self {
    case .gmail: "Gmail App"
    case .inApp: "In-App Browser"
    case .safari: "Safari"
    }
  }

  var systemImage: String {
    switch self {
    case .gmail: "envelope"
    case .inApp: "rectangle.portrait.on.rectangle.portrait"
    case .safari: "safari"
    }
  }

  var target: EmailDraftOpener.Target { .init(id: rawValue, title: title, systemImage: systemImage) }

  /// `x-safari-https://…` makes Safari open a link an app would otherwise claim.
  static func safariURL(_ url: URL) -> URL? {
    guard let scheme = url.scheme, scheme == "https" || scheme == "http" else { return nil }
    var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    components?.scheme = "x-safari-\(scheme)"
    return components?.url
  }

  /// The Gmail app's own scheme: opens the app (its inbox) when the link isn't claimed.
  static let gmailAppURL = URL(string: "googlegmail://")!
}

extension SharedKey where Self == AppStorageKey<String>.Default {
  /// Where a draft row opens a draft on this device (`EmailDraftOpenTarget`).
  static var emailDraftOpenIn: Self {
    Self[.appStorage("emailDraftOpenIn"), default: EmailDraftOpenTarget.gmail.rawValue]
  }
}

/// Puts the phone's draft opener in the environment of everything below.
struct EmailDraftOpening: ViewModifier {
  @Environment(\.openURL) private var openURL
  @Shared(.emailDraftOpenIn) private var openIn

  func body(content: Content) -> some View {
    content.environment(\.emailDraftOpener, opener)
  }

  private var opener: EmailDraftOpener {
    let openURL = openURL
    let shared = $openIn
    return EmailDraftOpener(
      resolved: { _ in (EmailDraftOpenTarget(rawValue: shared.wrappedValue) ?? .gmail).target },
      targets: { _ in EmailDraftOpenTarget.allCases.map(\.target) },
      open: { draft, target, remember in
        guard let url = draft.link, let choice = EmailDraftOpenTarget(rawValue: target.id) else { return }
        if remember { shared.withLock { $0 = choice.rawValue } }
        Self.open(url, in: choice, openURL: openURL)
      }
    )
  }

  @MainActor
  static func open(_ url: URL, in target: EmailDraftOpenTarget, openURL: OpenURLAction) {
    switch target {
    case .inApp:
      openURL(url, prefersInApp: true)
    case .safari:
      UIApplication.shared.open(EmailDraftOpenTarget.safariURL(url) ?? url) { opened in
        if !opened { openURL(url, prefersInApp: true) }
      }
    case .gmail:
      // Gmail's link goes to the app when it claims it; otherwise the app's
      // own scheme; without the app, the in-app browser.
      UIApplication.shared.open(url, options: [.universalLinksOnly: true]) { claimed in
        guard !claimed else { return }
        UIApplication.shared.open(EmailDraftOpenTarget.gmailAppURL) { opened in
          if !opened { openURL(url, prefersInApp: true) }
        }
      }
    }
  }
}

extension View {
  func emailDraftOpening() -> some View { modifier(EmailDraftOpening()) }
}
