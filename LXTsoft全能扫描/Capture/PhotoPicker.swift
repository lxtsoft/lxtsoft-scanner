import SwiftUI
import PhotosUI

/// 系统照片选择器（iOS 14+，仅访问用户所选照片）
struct PhotoPicker: UIViewControllerRepresentable {
    var selectionLimit: Int = 0
    var onSelect: ([UIImage]) -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration(photoLibrary: .shared())
        config.filter = .images
        config.selectionLimit = selectionLimit
        let controller = PHPickerViewController(configuration: config)
        controller.delegate = context.coordinator
        return controller
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        private let parent: PhotoPicker

        init(_ parent: PhotoPicker) {
            self.parent = parent
        }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            if results.isEmpty {
                parent.onCancel()
                return
            }
            let group = DispatchGroup()
            let lock = NSLock()
            var images: [UIImage] = []

            for result in results {
                let provider = result.itemProvider
                guard provider.canLoadObject(ofClass: UIImage.self) else { continue }
                group.enter()
                provider.loadObject(ofClass: UIImage.self) { object, _ in
                    defer { group.leave() }
                    if let image = object as? UIImage {
                        lock.lock()
                        images.append(image)
                        lock.unlock()
                    }
                }
            }
            group.notify(queue: .main) {
                if images.isEmpty {
                    self.parent.onCancel()
                } else {
                    self.parent.onSelect(images)
                }
            }
        }
    }
}
