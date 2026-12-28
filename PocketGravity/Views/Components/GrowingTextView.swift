import SwiftUI
import UIKit

/// iOS 15-compatible auto-expanding multiline input wrapping UITextView
/// (avoids iOS 15 TextEditor opaque white background bugs & iOS 16-only axis:.vertical TextField).
struct GrowingTextView: UIViewRepresentable {
    @Binding var text: String
    @Binding var calculatedHeight: CGFloat
    var maxHeight: CGFloat = 110

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIView(context: Context) -> UITextView {
        let tv = UITextView()
        tv.delegate = context.coordinator
        tv.backgroundColor = .clear
        tv.font = UIFont.preferredFont(forTextStyle: .body)
        tv.textColor = .label
        tv.isScrollEnabled = false
        tv.textContainerInset = UIEdgeInsets(top: 8, left: 4, bottom: 8, right: 4)
        tv.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        tv.returnKeyType = .default
        return tv
    }

    func updateUIView(_ uiView: UITextView, context: Context) {
        if uiView.text != text {
            uiView.text = text
        }
        recalculateHeight(view: uiView)
    }

    private func recalculateHeight(view: UITextView) {
        let width = view.bounds.width > 10 ? view.bounds.width : (UIScreen.main.bounds.width - 130)
        let fittingSize = view.sizeThatFits(CGSize(width: width, height: .greatestFiniteMagnitude))
        let clamped = min(max(36, fittingSize.height), maxHeight)
        view.isScrollEnabled = fittingSize.height > maxHeight
        if abs(calculatedHeight - clamped) > 1.0 {
            DispatchQueue.main.async {
                self.calculatedHeight = clamped
            }
        }
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var parent: GrowingTextView

        init(_ parent: GrowingTextView) {
            self.parent = parent
        }

        func textViewDidChange(_ textView: UITextView) {
            parent.text = textView.text
            parent.recalculateHeight(view: textView)
        }
    }
}
