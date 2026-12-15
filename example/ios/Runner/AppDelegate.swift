/*
 * Copyright (c) 2022-present New Relic Corporation. All rights reserved.
 * SPDX-License-Identifier: Apache-2.0
 */

import UIKit
import Flutter

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    // TEST-ONLY (2026-09-29, hybrid-app Option C PoC — revert before merge).
    if let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "HybridPocNativeScreen") {
      HybridPocNativeScreen.register(with: registrar)
    }
  }
}

/// TEST-ONLY (2026-09-29, hybrid-app Option C PoC + detection probe — revert
/// before merge): native screens standing in for a hybrid/add-to-app app —
/// a plain UIKit screen (full-screen or page sheet), a native PlatformView,
/// and a native screen embedding a second Flutter engine. Logs app and
/// view-controller lifecycle as `[HybridProbe][ios-…]`.
final class HybridPocNativeScreen: NSObject {
  private static var pendingDismiss: FlutterResult?

  static func register(with registrar: FlutterPluginRegistrar) {
    registrar.register(ProbeNativeViewFactory(), withId: "hybrid_poc_native_view")
    observeAppLifecycle()

    let channel = FlutterMethodChannel(name: "hybrid_poc", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { call, result in
      let args = call.arguments as? [String: Any]
      let seconds = args?["seconds"] as? Int ?? 8
      switch call.method {
      case "presentNativeScreen":
        let partial = (args?["style"] as? String) == "partial"
        present(NativeScreenViewController(seconds: seconds, onDismissed: notifyDismissed),
                style: partial ? .pageSheet : .fullScreen, result: result)
      case "presentEmbeddedFlutter":
        present(EmbeddedFlutterViewController(seconds: seconds, onDismissed: notifyDismissed),
                style: .fullScreen, result: result)
      case "waitForNativeScreenDismissed":
        pendingDismiss = result
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }

  static func log(_ message: String) {
    NSLog("[HybridProbe][%@] @%lld", message, Int64(Date().timeIntervalSince1970 * 1000))
  }

  private static func notifyDismissed() {
    pendingDismiss?(true)
    pendingDismiss = nil
  }

  private static func present(_ screen: UIViewController,
                              style: UIModalPresentationStyle,
                              result: @escaping FlutterResult) {
    guard let presenter = topViewController() else {
      result(false)
      return
    }
    screen.modalPresentationStyle = style
    // No animation, so capture never sees a half-covered transition frame.
    presenter.present(screen, animated: false) { result(true) }
  }

  private static func observeAppLifecycle() {
    let events: [(Notification.Name, String)] = [
      (UIApplication.didBecomeActiveNotification, "didBecomeActive"),
      (UIApplication.willResignActiveNotification, "willResignActive"),
      (UIApplication.didEnterBackgroundNotification, "didEnterBackground"),
      (UIApplication.willEnterForegroundNotification, "willEnterForeground"),
    ]
    for (name, label) in events {
      NotificationCenter.default.addObserver(forName: name, object: nil, queue: .main) { _ in
        log("ios-app \(label)")
      }
    }
  }

  private static func topViewController() -> UIViewController? {
    let window = UIApplication.shared.connectedScenes
      .compactMap { $0 as? UIWindowScene }
      .flatMap { $0.windows }
      .first { $0.isKeyWindow }
    var top = window?.rootViewController
    while let presented = top?.presentedViewController { top = presented }
    return top
  }
}

/// A plain UIKit screen with a counter ticking every second; closes itself
/// after `seconds`.
private class NativeScreenViewController: UIViewController {
  let seconds: Int
  let onDismissed: () -> Void
  let counterLabel = UILabel()
  var titleText: String { "Native screen (UIKit, no Flutter)" }
  private var ticks = 0
  private var timer: Timer?

  init(seconds: Int, onDismissed: @escaping () -> Void) {
    self.seconds = seconds
    self.onDismissed = onDismissed
    super.init(nibName: nil, bundle: nil)
  }

  required init?(coder: NSCoder) { fatalError("not used") }

  override func viewDidLoad() {
    super.viewDidLoad()
    view.backgroundColor = .systemTeal

    let title = UILabel()
    title.text = titleText
    title.font = .boldSystemFont(ofSize: 22)

    counterLabel.font = .monospacedDigitSystemFont(ofSize: 40, weight: .semibold)
    updateCounter()

    let close = UIButton(type: .system)
    close.setTitle("Back to Flutter", for: .normal)
    close.addTarget(self, action: #selector(closeTapped), for: .touchUpInside)

    let stack = UIStackView(arrangedSubviews: [title, counterLabel, close])
    stack.axis = .vertical
    stack.alignment = .center
    stack.spacing = 24
    stack.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(stack)
    NSLayoutConstraint.activate([
      stack.centerXAnchor.constraint(equalTo: view.centerXAnchor),
      stack.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 40),
    ])
  }

  override func viewDidAppear(_ animated: Bool) {
    super.viewDidAppear(animated)
    HybridPocNativeScreen.log("ios-vc \(type(of: self)) viewDidAppear")
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      guard let self else { return }
      self.ticks += 1
      self.updateCounter()
      if self.ticks >= self.seconds { self.closeTapped() }
    }
  }

  override func viewDidDisappear(_ animated: Bool) {
    super.viewDidDisappear(animated)
    HybridPocNativeScreen.log("ios-vc \(type(of: self)) viewDidDisappear")
  }

  private func updateCounter() {
    counterLabel.text = "Native tick \(ticks)"
  }

  @objc func closeTapped() {
    timer?.invalidate()
    timer = nil
    dismiss(animated: false) { [onDismissed] in onDismissed() }
  }
}

/// A native screen whose bottom part embeds a second Flutter engine
/// (running `embeddedMain`) as a child FlutterViewController.
private final class EmbeddedFlutterViewController: NativeScreenViewController {
  override var titleText: String { "Native screen + embedded Flutter" }
  private let engine = FlutterEngine(name: "hybrid_poc_embedded")
  private var flutterChild: FlutterViewController?

  override func viewDidLoad() {
    super.viewDidLoad()
    engine.run(withEntrypoint: "embeddedMain")
    GeneratedPluginRegistrant.register(with: engine)
    let child = FlutterViewController(engine: engine, nibName: nil, bundle: nil)
    addChild(child)
    child.view.translatesAutoresizingMaskIntoConstraints = false
    view.addSubview(child.view)
    NSLayoutConstraint.activate([
      child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
      child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
      child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
      child.view.heightAnchor.constraint(equalTo: view.heightAnchor, multiplier: 0.5),
    ])
    child.didMove(toParent: self)
    flutterChild = child
  }

  override func closeTapped() {
    super.closeTapped()
    flutterChild?.willMove(toParent: nil)
    flutterChild?.view.removeFromSuperview()
    flutterChild?.removeFromParent()
    flutterChild = nil
    engine.destroyContext()
  }
}

/// S3: a native UIKit view embedded in a Flutter screen as a PlatformView.
private final class ProbeNativeViewFactory: NSObject, FlutterPlatformViewFactory {
  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64,
              arguments args: Any?) -> FlutterPlatformView {
    ProbeNativeView(frame: frame)
  }
}

private final class ProbeNativeView: NSObject, FlutterPlatformView {
  private let container: UIView
  private let label = UILabel()
  private var timer: Timer?
  private var ticks = 0

  init(frame: CGRect) {
    container = UIView(frame: frame)
    super.init()
    container.backgroundColor = .systemTeal
    label.font = .boldSystemFont(ofSize: 20)
    label.text = "PlatformView (UIKit) tick 0"
    label.translatesAutoresizingMaskIntoConstraints = false
    container.addSubview(label)
    NSLayoutConstraint.activate([
      label.centerXAnchor.constraint(equalTo: container.centerXAnchor),
      label.centerYAnchor.constraint(equalTo: container.centerYAnchor),
    ])
    timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
      guard let self else { return }
      self.ticks += 1
      self.label.text = "PlatformView (UIKit) tick \(self.ticks)"
    }
  }

  func view() -> UIView { container }

  deinit { timer?.invalidate() }
}
