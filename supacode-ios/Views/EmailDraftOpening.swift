import SafariServices
import Sharing
import SupacodeRemoteKit
import SupacodeUI
import SwiftUI
import UIKit

/// Fork (email drafts): where the phone opens a Claude panel draft. A device
/// preference (Settings → Email Drafts, or a row's "Open In" menu).
///
/// On a phone nothing lands on one draft (verified on device, 2026-12-16): the
/// Gmail app ignores both web links and its `googlegmail:///cv=` scheme, and
/// Google redirects the desktop compose link to mobile Gmail's inbox. Mobile
/// Gmail does honor `#tl/Drafts`, so the browser targets open the Drafts
/// folder, where the newest draft is on top.
enum EmailDraftOpenTarget: String, CaseIterable, Identifiable, Sendable {
  /// Safari itself, never the Gmail app.
  case safari
  /// A Safari sheet inside Supacode Remote.
  case inApp
  /// The Gmail app, which can only open on its inbox.
  case gmail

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

  /// Mobile Gmail's Drafts folder for the draft's account.
  static func draftsURL(account: String?) -> URL {
    var components = URLComponents(string: "https://mail.google.com/mail/mu/mp/")!
    if let account, !account.isEmpty {
      components.queryItems = [URLQueryItem(name: "authuser", value: account)]
    }
    components.fragment = "tl/Drafts"
    return components.url!
  }

  /// `x-safari-https://…` makes Safari open a link an app would otherwise claim.
  static func safariURL(_ url: URL) -> URL? {
    guard let scheme = url.scheme, scheme == "https" || scheme == "http" else { return nil }
    var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
    components?.scheme = "x-safari-\(scheme)"
    return components?.url
  }

  /// The Gmail app's own scheme: opens the app on its inbox.
  static let gmailAppURL = URL(string: "googlegmail://")!
}

extension SharedKey where Self == AppStorageKey<String>.Default {
  /// Where a draft row opens a draft on this device (`EmailDraftOpenTarget`).
  static var emailDraftOpenIn: Self {
    Self[.appStorage("emailDraftOpenIn"), default: EmailDraftOpenTarget.safari.rawValue]
  }
}

/// Puts the phone's draft opener in the environment of everything below.
struct EmailDraftOpening: ViewModifier {
  @Shared(.emailDraftOpenIn) private var openIn

  func body(content: Content) -> some View {
    content.environment(\.emailDraftOpener, opener)
  }

  private var opener: EmailDraftOpener {
    let shared = $openIn
    return EmailDraftOpener(
      resolved: { _ in (EmailDraftOpenTarget(rawValue: shared.wrappedValue) ?? .safari).target },
      targets: { _ in EmailDraftOpenTarget.allCases.map(\.target) },
      open: { draft, target, remember in
        guard let choice = EmailDraftOpenTarget(rawValue: target.id) else { return }
        if remember { shared.withLock { $0 = choice.rawValue } }
        Self.open(EmailDraftOpenTarget.draftsURL(account: draft.account), in: choice)
      }
    )
  }

  @MainActor
  static func open(_ url: URL, in target: EmailDraftOpenTarget) {
    switch target {
    case .inApp:
      presentInApp(url)
    case .safari:
      UIApplication.shared.open(EmailDraftOpenTarget.safariURL(url) ?? url) { opened in
        if !opened { presentInApp(url) }
      }
    case .gmail:
      UIApplication.shared.open(EmailDraftOpenTarget.gmailAppURL) { opened in
        if !opened { presentInApp(url) }
      }
    }
  }

  /// A Safari sheet over whatever is on top, the Claude panel sheet included:
  /// SwiftUI's `openURL(_:prefersInApp:)` presents nothing from inside a sheet.
  @MainActor
  static func presentInApp(_ url: URL) {
    let scene = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .first { $0.activationState == .foregroundActive }
    guard var top = scene?.keyWindow?.rootViewController else { return }
    while let presented = top.presentedViewController, !presented.isBeingDismissed { top = presented }
    let safari = SFSafariViewController(url: url)
    safari.dismissButtonStyle = .done
    top.present(safari, animated: true)
  }
}

extension View {
  func emailDraftOpening() -> some View { modifier(EmailDraftOpening()) }
}
