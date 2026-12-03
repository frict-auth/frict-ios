import AVFoundation
import SwiftUI

/// Reads QR codes from the back camera. `onCode` returns true to stop at that code. Frames
/// stay on the phone.
struct QRScannerView: UIViewControllerRepresentable {
  let onCode: @MainActor (String) -> Bool

  func makeUIViewController(context: Context) -> QRScannerController {
    QRScannerController(onCode: onCode)
  }

  func updateUIViewController(_ controller: QRScannerController, context: Context) {}
}

final class QRScannerController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
  private let onCode: @MainActor (String) -> Bool
  private let session = AVCaptureSession()
  private var lastCode: String?

  init(onCode: @escaping @MainActor (String) -> Bool) {
    self.onCode = onCode
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { nil }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .black
    let output = AVCaptureMetadataOutput()
    guard let camera = AVCaptureDevice.default(for: .video),
      let input = try? AVCaptureDeviceInput(device: camera),
      session.canAddInput(input), session.canAddOutput(output)
    else { return }
    session.addInput(input)
    session.addOutput(output)
    output.setMetadataObjectsDelegate(self, queue: .main)
    output.metadataObjectTypes = [.qr]
    let preview = AVCaptureVideoPreviewLayer(session: session)
    preview.videoGravity = .resizeAspectFill
    preview.frame = view.layer.bounds
    view.layer.addSublayer(preview)
  }

  override func viewWillAppear(_ animated: Bool) {
    super.viewWillAppear(animated)
    session.startRunning()
  }

  override func viewWillDisappear(_ animated: Bool) {
    super.viewWillDisappear(animated)
    session.stopRunning()
  }

  nonisolated func metadataOutput(
    _ output: AVCaptureMetadataOutput, didOutput objects: [AVMetadataObject],
    from connection: AVCaptureConnection
  ) {
    let codes = objects.compactMap { ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }
    MainActor.assumeIsolated {
      for code in codes where code != lastCode {
        lastCode = code
        if onCode(code) {
          session.stopRunning()
          return
        }
      }
    }
  }
}
