import SwiftUI
import AVFoundation
import UIKit

/// 原生相机：直接拍摄并保留未经处理的镜头原片，供后续自动检测、透视矫正与增强
/// 与系统 VNDocumentCameraViewController 不同，此处保存的 original 是真正的原始照片
struct ManualDocumentCamera: UIViewControllerRepresentable {
    var onFinish: ([UIImage]) -> Void
    var onCancel: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> ManualCameraViewController {
        let vc = ManualCameraViewController()
        vc.onFinish = context.coordinator.parent.onFinish
        vc.onCancel = context.coordinator.parent.onCancel
        return vc
    }

    func updateUIViewController(_ uiViewController: ManualCameraViewController, context: Context) {}

    final class Coordinator: NSObject {
        let parent: ManualDocumentCamera
        init(_ parent: ManualDocumentCamera) { self.parent = parent }
    }
}

final class ManualCameraViewController: UIViewController, AVCapturePhotoCaptureDelegate {
    var onFinish: (([UIImage]) -> Void)?
    var onCancel: (() -> Void)?

    private let session = AVCaptureSession()
    private let photoOutput = AVCapturePhotoOutput()
    private let previewLayer = AVCaptureVideoPreviewLayer()
    private var captured: [UIImage] = []
    private var flashEnabled = false
    private var isShooting = false

    private let cancelButton = UIButton(type: .system)
    private let doneButton = UIButton(type: .system)
    private let flashButton = UIButton(type: .system)
    private let countLabel = UILabel()
    private let shutterButton = UIButton(type: .custom)
    private let messageLabel = UILabel()
    private let backButton = UIButton(type: .system)

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        setupUI()
        checkPermission()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer.frame = view.bounds
    }

    private func setupUI() {
        previewLayer.videoGravity = .resizeAspectFill
        previewLayer.session = session
        view.layer.insertSublayer(previewLayer, at: 0)

        cancelButton.setTitle("取消", for: .normal)
        cancelButton.titleLabel?.font = .systemFont(ofSize: 16)
        cancelButton.addTarget(self, action: #selector(cancel), for: .touchUpInside)

        doneButton.setTitle("完成", for: .normal)
        doneButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        doneButton.addTarget(self, action: #selector(finish), for: .touchUpInside)

        countLabel.text = "已拍 0 页 · 保留原始照片"
        countLabel.textColor = .white
        countLabel.font = .systemFont(ofSize: 13, weight: .medium)
        countLabel.textAlignment = .center

        let topBar = UIView()
        topBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(topBar)
        for item in [cancelButton, countLabel, doneButton] {
            item.translatesAutoresizingMaskIntoConstraints = false
            topBar.addSubview(item)
        }
        NSLayoutConstraint.activate([
            topBar.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor),
            topBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            topBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            topBar.heightAnchor.constraint(equalToConstant: 44),
            cancelButton.leadingAnchor.constraint(equalTo: topBar.leadingAnchor),
            cancelButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            doneButton.trailingAnchor.constraint(equalTo: topBar.trailingAnchor),
            doneButton.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            countLabel.centerXAnchor.constraint(equalTo: topBar.centerXAnchor),
            countLabel.centerYAnchor.constraint(equalTo: topBar.centerYAnchor),
            countLabel.widthAnchor.constraint(lessThanOrEqualTo: topBar.widthAnchor, multiplier: 0.55)
        ])

        flashButton.setTitle("闪光灯：关", for: .normal)
        flashButton.titleLabel?.font = .systemFont(ofSize: 14, weight: .medium)
        flashButton.addTarget(self, action: #selector(toggleFlash), for: .touchUpInside)

        shutterButton.backgroundColor = .white
        shutterButton.layer.cornerRadius = 36
        shutterButton.layer.borderWidth = 4
        shutterButton.layer.borderColor = UIColor.white.withAlphaComponent(0.45).cgColor
        shutterButton.addTarget(self, action: #selector(takePhoto), for: .touchUpInside)

        let hintLabel = UILabel()
        hintLabel.text = "对准纸张四角，可连续拍摄多页"
        hintLabel.textColor = UIColor.white.withAlphaComponent(0.75)
        hintLabel.font = .systemFont(ofSize: 12)
        hintLabel.textAlignment = .center

        let bottomBar = UIView()
        bottomBar.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(bottomBar)
        for item in [flashButton, shutterButton, hintLabel] {
            item.translatesAutoresizingMaskIntoConstraints = false
            bottomBar.addSubview(item)
        }
        NSLayoutConstraint.activate([
            bottomBar.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 20),
            bottomBar.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -20),
            bottomBar.bottomAnchor.constraint(equalTo: view.safeAreaLayoutGuide.bottomAnchor, constant: -12),
            bottomBar.heightAnchor.constraint(equalToConstant: 118),
            shutterButton.centerXAnchor.constraint(equalTo: bottomBar.centerXAnchor),
            shutterButton.topAnchor.constraint(equalTo: bottomBar.topAnchor),
            shutterButton.widthAnchor.constraint(equalToConstant: 72),
            shutterButton.heightAnchor.constraint(equalToConstant: 72),
            hintLabel.topAnchor.constraint(equalTo: shutterButton.bottomAnchor, constant: 10),
            hintLabel.centerXAnchor.constraint(equalTo: bottomBar.centerXAnchor),
            flashButton.leadingAnchor.constraint(equalTo: bottomBar.leadingAnchor),
            flashButton.centerYAnchor.constraint(equalTo: shutterButton.centerYAnchor)
        ])

        messageLabel.textColor = .white
        messageLabel.font = .systemFont(ofSize: 15)
        messageLabel.textAlignment = .center
        messageLabel.numberOfLines = 0
        messageLabel.isHidden = true
        messageLabel.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(messageLabel)
        NSLayoutConstraint.activate([
            messageLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            messageLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
            messageLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 32),
            messageLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -32)
        ])

        backButton.setTitle("返回", for: .normal)
        backButton.titleLabel?.font = .systemFont(ofSize: 16, weight: .semibold)
        backButton.addTarget(self, action: #selector(cancel), for: .touchUpInside)
        backButton.isHidden = true
        backButton.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(backButton)
        NSLayoutConstraint.activate([
            backButton.centerXAnchor.constraint(equalTo: view.centerXAnchor),
            backButton.topAnchor.constraint(equalTo: messageLabel.bottomAnchor, constant: 24)
        ])
    }

    private func checkPermission() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            setupCamera()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                DispatchQueue.main.async {
                    if granted { self?.setupCamera() }
                    else { self?.showMessage("需要相机权限才能拍摄文档，请在系统设置中开启。") }
                }
            }
        default:
            showMessage("相机权限受限，请在系统设置中允许「LXTsoft全能扫描」使用相机。")
        }
    }

    private func setupCamera() {
        session.beginConfiguration()
        session.sessionPreset = .photo
        guard let device = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .back),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input), session.canAddOutput(photoOutput) else {
            session.commitConfiguration()
            showMessage("无法启动相机，请检查设备或重试。")
            return
        }
        session.addInput(input)
        session.addOutput(photoOutput)
        session.commitConfiguration()
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.startRunning()
        }
    }

    private func showMessage(_ text: String) {
        messageLabel.text = text
        messageLabel.isHidden = false
        backButton.isHidden = false
        shutterButton.isHidden = true
        flashButton.isHidden = true
    }

    @objc private func toggleFlash() {
        flashEnabled.toggle()
        flashButton.setTitle(flashEnabled ? "闪光灯：开" : "闪光灯：关", for: .normal)
    }

    @objc private func takePhoto() {
        guard !isShooting, session.isRunning else { return }
        isShooting = true
        shutterButton.isEnabled = false
        let settings = AVCapturePhotoSettings()
        settings.flashMode = flashEnabled ? .on : .off
        photoOutput.capturePhoto(with: settings, delegate: self)
    }

    func photoOutput(_ output: AVCapturePhotoOutput,
                     didFinishProcessingPhoto photo: AVCapturePhoto,
                     error: Error?) {
        defer {
            DispatchQueue.main.async {
                self.isShooting = false
                self.shutterButton.isEnabled = true
            }
        }
        guard error == nil,
              let data = photo.fileDataRepresentation(),
              let image = UIImage(data: data) else { return }
        let original = ImageProcessing.normalized(image)
        DispatchQueue.main.async {
            self.captured.append(original)
            self.countLabel.text = "已拍 \(self.captured.count) 页 · 保留原始照片"
        }
    }

    @objc private func finish() {
        let images = captured
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.stopRunning()
            DispatchQueue.main.async { self?.onFinish?(images) }
        }
    }

    @objc private func cancel() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            self?.session.stopRunning()
            DispatchQueue.main.async { self?.onCancel?() }
        }
    }
}
