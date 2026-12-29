import SwiftUI
import UIKit
import PhotosUI
import UniformTypeIdentifiers
import WebKit

// MARK: - iOS 14+ Photo Picker (replaces iOS 16+ PhotosPicker)

struct PhotoPickerView: UIViewControllerRepresentable {
    var onImagePicked: (MessageAttachment) -> Void
    @Environment(\.presentationMode) private var presentationMode

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.selectionLimit = 1
        config.filter = .images
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let parent: PhotoPickerView

        init(_ parent: PhotoPickerView) {
            self.parent = parent
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            parent.presentationMode.wrappedValue.dismiss()
            guard let provider = results.first?.itemProvider,
                  provider.canLoadObject(ofClass: UIImage.self) else { return }

            provider.loadObject(ofClass: UIImage.self) { object, _ in
                guard let image = object as? UIImage else { return }
                let resized = Self.downscale(image: image, maxDimension: 1280)
                guard let jpeg = resized.jpegData(compressionQuality: 0.78) else { return }
                let attID = UUID()
                let savedPath = AttachmentStore.shared.saveImageData(jpeg, id: attID, fileExtension: "jpg")
                let att = MessageAttachment(
                    id: attID,
                    kind: .image,
                    fileName: "image_\(Int(Date().timeIntervalSince1970)).jpg",
                    mimeType: "image/jpeg",
                    base64Data: savedPath == nil ? jpeg.base64EncodedString() : "",
                    localRelativePath: savedPath
                )
                DispatchQueue.main.async {
                    self.parent.onImagePicked(att)
                }
            }
        }

        private static func downscale(image: UIImage, maxDimension: CGFloat) -> UIImage {
            let size = image.size
            let maxSide = max(size.width, size.height)
            guard maxSide > maxDimension else { return image }
            let scale = maxDimension / maxSide
            let target = CGSize(width: size.width * scale, height: size.height * scale)
            let renderer = UIGraphicsImageRenderer(size: target)
            return renderer.image { _ in
                image.draw(in: CGRect(origin: .zero, size: target))
            }
        }
    }
}

// MARK: - iOS 14+ Document / Folder Picker (for SKILL.md & Workspace Imports)

struct DocumentImportPicker: UIViewControllerRepresentable {
    var contentTypes: [UTType]
    var onPick: (URL) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> UIDocumentPickerViewController {
        let picker = UIDocumentPickerViewController(forOpeningContentTypes: contentTypes, asCopy: false)
        picker.allowsMultipleSelection = false
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ uiViewController: UIDocumentPickerViewController, context: Context) {}

    final class Coordinator: NSObject, UIDocumentPickerDelegate {
        let parent: DocumentImportPicker

        init(_ parent: DocumentImportPicker) {
            self.parent = parent
        }

        func documentPicker(_ controller: UIDocumentPickerViewController, didPickDocumentsAt urls: [URL]) {
            if let first = urls.first {
                parent.onPick(first)
            }
        }
    }
}

// MARK: - iOS 13+ Share Sheet (replaces iOS 16+ ShareLink)

struct ShareSheetView: UIViewControllerRepresentable {
    var items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

// MARK: - Interactive HTML Artifact WebView Preview

struct HTMLWebView: UIViewRepresentable {
    let htmlContent: String
    var baseURL: URL? = nil

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        let webView = WKWebView(frame: .zero, configuration: config)
        webView.isOpaque = false
        webView.backgroundColor = .clear
        return webView
    }

    func updateUIView(_ webView: WKWebView, context: Context) {
        webView.loadHTMLString(htmlContent, baseURL: baseURL)
    }
}
