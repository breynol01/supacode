import SupacodeRemoteKit
import SupacodeWatchKit
import SwiftUI
import UserNotifications
import WatchKit

/// The dynamic notification interface for a prompt's push: the real option
/// labels and descriptions, and the plan's opening. The category's numbered
/// buttons follow it; the iPhone runs them.
struct PromptNotificationView: View {
  let title: String
  let message: String
  let prompt: RemotePushPrompt?

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title)
        .font(.caption)
        .foregroundStyle(.secondary)
      if let prompt {
        PromptSummaryContent(prompt: prompt)
      } else {
        Text(message)
          .font(.body)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
  }
}

final class PromptNotificationController: WKUserNotificationHostingController<PromptNotificationView> {
  private var title = ""
  private var text = ""
  private var prompt: RemotePushPrompt?

  nonisolated deinit {}

  override var body: PromptNotificationView {
    PromptNotificationView(title: title, message: text, prompt: prompt)
  }

  override func didReceive(_ notification: UNNotification) {
    let content = notification.request.content
    title = content.title
    text = content.body
    prompt = RemotePushPayload(userInfo: content.userInfo)?.prompt
  }
}
