import SwiftUI
import UIKit

/// Native selection handles and copy menu, with local code / browser actions.
struct SMSBodyView: UIViewRepresentable {
    let text: String
    let outgoing: Bool
    var onDelete: (() -> Void)? = nil
    var onCopied: () -> Void = {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }
    func makeUIView(context: Context) -> UITextView {
        let view = UITextView()
        view.isEditable = false; view.isSelectable = true; view.isScrollEnabled = false
        view.backgroundColor = .clear; view.textContainerInset = .zero
        view.textContainer.lineFragmentPadding = 0
        view.adjustsFontForContentSizeCategory = true
        view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        view.delegate = context.coordinator
        return view
    }
    func updateUIView(_ view: UITextView, context: Context) {
        context.coordinator.parent = self
        let content = NSMutableAttributedString(string: text, attributes: [
            .font: UIFont.preferredFont(forTextStyle: .body),
            .foregroundColor: outgoing ? UIColor.white : UIColor.label
        ])
        for item in smsContentLinks(text) {
            let target: URL
            switch item.kind {
            case .code(let code): target = URL(string: "pocketcpe-code://copy/" + code)!
            case .website(let url): target = url
            }
            content.addAttributes([.link: target, .foregroundColor: UIColor.systemBlue, .underlineStyle: NSUnderlineStyle.single.rawValue], range: item.range)
        }
        view.linkTextAttributes = [.foregroundColor: UIColor.systemBlue, .underlineStyle: NSUnderlineStyle.single.rawValue]
        // Refreshes must not reset the user's current text selection.
        if !view.attributedText.isEqual(to: content) { view.attributedText = content }
    }
    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextView, context: Context) -> CGSize? {
        let offered = proposal.width ?? 280
        let available = offered.isFinite ? max(1, offered) : 280
        let rect = uiView.attributedText.boundingRect(with: CGSize(width: available, height: .greatestFiniteMagnitude), options: [.usesLineFragmentOrigin, .usesFontLeading], context: nil)
        let width = min(available, max(20, ceil(rect.width) + 1))
        return CGSize(width: width, height: max(22, ceil(uiView.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude)).height)))
    }
    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: SMSBodyView
        init(_ parent: SMSBodyView) { self.parent = parent }
        func textView(_ textView: UITextView, primaryActionFor textItem: UITextItem, defaultAction: UIAction) -> UIAction? {
            guard case .link(let url) = textItem.content else { return defaultAction }
            return UIAction { [weak self] _ in self?.activate(url) }
        }
        private func activate(_ url: URL) {
            if url.scheme == "pocketcpe-code", url.host == "copy" {
                let code = String(url.path.dropFirst())
                guard code.range(of: #"^(?:[0-9]{4}|[0-9]{6})$"#, options: .regularExpression) != nil else { return }
                UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: code]], options: [.localOnly: true])
                UINotificationFeedbackGenerator().notificationOccurred(.success)
                parent.onCopied(); return
            }
            if ["http", "https"].contains(url.scheme?.lowercased() ?? ""), url.host != nil {
                UIApplication.shared.open(url)
            }
        }
        func textView(_ textView: UITextView, editMenuForTextIn range: NSRange, suggestedActions: [UIMenuElement]) -> UIMenu? {
            messageMenu(suggestedActions)
        }
        func textView(_ textView: UITextView, menuConfigurationFor textItem: UITextItem, defaultMenu: UIMenu) -> UITextItem.MenuConfiguration? {
            guard case .link(let url) = textItem.content else { return nil }
            let title = url.scheme == "pocketcpe-code" ? "复制验证码" : "在默认浏览器中打开"
            let actions: [UIMenuElement] = [
                UIAction(title: title) { [weak self] _ in self?.activate(url) },
                UIAction(title: "选择文字") { [weak textView] _ in textView?.becomeFirstResponder(); textView?.selectAll(nil) }
            ]
            return UITextItem.MenuConfiguration(menu: messageMenu(actions))
        }
        private func messageMenu(_ suggestedActions: [UIMenuElement]) -> UIMenu {
            var actions = suggestedActions
            actions.append(UIAction(title: "复制整条信息", image: UIImage(systemName: "doc.on.doc")) { [weak self] _ in
                guard let self else { return }; UIPasteboard.general.string = self.parent.text
            })
            if let delete = parent.onDelete {
                actions.append(UIAction(title: "删除这条信息", image: UIImage(systemName: "trash"), attributes: .destructive) { _ in delete() })
            }
            return UIMenu(children: actions)
        }
    }
}
