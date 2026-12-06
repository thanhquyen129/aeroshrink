import UIKit

enum ShareHandoffPresenter {
    static func attemptOpenMainApp(token: String, from viewController: UIViewController) {
        let url = ShareAppGroupPaths.handoffURL(token: token)
        var responder: UIResponder? = viewController
        let selector = sel_registerName("openURL:")
        while let current = responder {
            if current.responds(to: selector) {
                _ = current.perform(selector, with: url)
                break
            }
            responder = current.next
        }
    }

    static func makeHandoffInstructionView(token: String) -> UIView {
        let stack = UIStackView()
        stack.axis = .vertical
        stack.spacing = 12
        stack.alignment = .fill
        stack.translatesAutoresizingMaskIntoConstraints = false

        let title = UILabel()
        title.text = AeroShrinkL10n.string("ios.handoff.title")
        title.font = .preferredFont(forTextStyle: .headline)
        title.textAlignment = .center
        title.numberOfLines = 0

        let body = UILabel()
        body.text = AeroShrinkL10n.string("ios.handoff.body", token)
        body.font = .preferredFont(forTextStyle: .subheadline)
        body.textColor = .secondaryLabel
        body.textAlignment = .center
        body.numberOfLines = 0

        stack.addArrangedSubview(title)
        stack.addArrangedSubview(body)
        return stack
    }
}