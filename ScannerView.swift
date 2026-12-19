import SwiftUI
import AVFoundation
import Vision

/// 相机实时扫码视图（iOS 原生 AVFoundation）
struct CameraScannerSheet: View {
    let onScanned: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var torchOn = false
    @State private var errorMsg = ""

    var body: some View {
        ZStack {
            ScannerRepresentable(torchOn: $torchOn, onScanned: { code in
                onScanned(code)
                dismiss()
            }, onError: { msg in
                errorMsg = msg
            })
            .ignoresSafeArea()

            VStack {
                HStack {
                    Text("将书背 ISBN 条码对准画面")
                        .font(.subheadline.bold())
                        .foregroundColor(.white)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.55))
                        .clipShape(Capsule())
                    Spacer()
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark.circle.fill")
                            .font(.title)
                            .foregroundColor(.white)
                    }
                }
                .padding()

                Spacer()

                if !errorMsg.isEmpty {
                    Text(errorMsg)
                        .font(.footnote)
                        .foregroundColor(.white)
                        .padding()
                        .background(.red.opacity(0.8))
                        .cornerRadius(10)
                        .padding()
                } else {
                    RoundedRectangle(cornerRadius: 12)
                        .stroke(Color.green, lineWidth: 2.5)
                        .frame(width: 280, height: 150)
                }

                Spacer()

                Button {
                    torchOn.toggle()
                } label: {
                    Label(torchOn ? "关闭手电筒" : "打开手电筒",
                          systemImage: torchOn ? "flashlight.on.fill" : "flashlight.off.fill")
                        .font(.subheadline.bold())
                        .foregroundColor(.white)
                        .padding(.horizontal, 20)
                        .padding(.vertical, 12)
                        .background(.black.opacity(0.6))
                        .clipShape(Capsule())
                }
                .padding(.bottom, 36)
            }
        }
    }
}

struct ScannerRepresentable: UIViewControllerRepresentable {
    @Binding var torchOn: Bool
    let onScanned: (String) -> Void
    let onError: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerVC {
        let vc = ScannerVC()
        vc.onScanned = onScanned
        vc.onError = onError
        return vc
    }

    func updateUIViewController(_ uiViewController: ScannerVC, context: Context) {
        uiViewController.setTorch(torchOn)
    }
}

final class ScannerVC: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onScanned: ((String) -> Void)?
    var onError: ((String) -> Void)?

    private let session = AVCaptureSession()
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var delivered = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        checkAndStart()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        setTorch(false)
        if session.isRunning {
            DispatchQueue.global(qos: .userInitiated).async { self.session.stopRunning() }
        }
    }

    private func checkAndStart() {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            setupCamera()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { ok in
                DispatchQueue.main.async {
                    if ok { self.setupCamera() } else { self.onError?("未获得相机权限，请在系统设置中开启") }
                }
            }
        default:
            onError?("未获得相机权限，请在系统设置中开启")
        }
    }

    private func setupCamera() {
        guard let device = AVCaptureDevice.default(for: .video) else {
            onError?("当前设备没有可用摄像头")
            return
        }
        do {
            let input = try AVCaptureDeviceInput(device: device)
            if session.canAddInput(input) { session.addInput(input) }
            let output = AVCaptureMetadataOutput()
            if session.canAddOutput(output) {
                session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
                output.metadataObjectTypes = [.ean13, .ean8, .code128, .code39, .upce, .qr]
            }
            let layer = AVCaptureVideoPreviewLayer(session: session)
            layer.videoGravity = .resizeAspectFill
            layer.frame = view.bounds
            view.layer.addSublayer(layer)
            previewLayer = layer
            DispatchQueue.global(qos: .userInitiated).async { self.session.startRunning() }
        } catch {
            onError?("相机启动失败：\(error.localizedDescription)")
        }
    }

    func setTorch(_ on: Bool) {
        guard let device = AVCaptureDevice.default(for: .video), device.hasTorch else { return }
        try? device.lockForConfiguration()
        device.torchMode = on ? .on : .off
        device.unlockForConfiguration()
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput,
                        didOutput metadataObjects: [AVMetadataObject],
                        from connection: AVCaptureConnection) {
        guard !delivered,
              let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              let val = obj.stringValue, !val.isEmpty else { return }
        delivered = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()
        DispatchQueue.global(qos: .userInitiated).async { self.session.stopRunning() }
        onScanned?(val)
    }
}

/// 相册照片条码识别（Apple Vision 框架）
enum BarcodeImageDecoder {
    static func decode(imageData: Data) async -> String? {
        guard let uiImage = UIImage(data: imageData), let cgImage = uiImage.cgImage else { return nil }
        return await withCheckedContinuation { cont in
            DispatchQueue.global(qos: .userInitiated).async {
                let req = VNDetectBarcodesRequest()
                req.symbologies = [.ean13, .ean8, .code128, .code39, .upce, .qr]
                let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
                do {
                    try handler.perform([req])
                    let code = req.results?.first?.payloadStringValue
                    cont.resume(returning: code)
                } catch {
                    cont.resume(returning: nil)
                }
            }
        }
    }
}
