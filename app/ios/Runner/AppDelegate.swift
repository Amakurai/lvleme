import Flutter
import UIKit
import UserNotifications

/// Bridges `UIScene` deep-link callbacks from `FlutterSceneDelegate` into
/// `LocationTelemetryManager` so `lvleme://pair?code=XXXXXX` works on both
/// modern UIScene cold/warm launches and legacy `UIApplicationDelegate` flows.
private final class SceneDeepLinkBridge: NSObject, FlutterSceneLifeCycleDelegate {
  private weak var telemetryManager: LocationTelemetryManager?

  init(telemetryManager: LocationTelemetryManager) {
    self.telemetryManager = telemetryManager
    super.init()
  }

  @objc func scene(
    _ scene: UIScene,
    willConnectTo session: UISceneSession,
    options connectionOptions: UIScene.ConnectionOptions?
  ) -> Bool {
    guard let contexts = connectionOptions?.urlContexts, !contexts.isEmpty else {
      return false
    }
    var handled = false
    for context in contexts {
      if telemetryManager?.handleDeepLinkURL(context.url, isColdLaunch: true) == true {
        handled = true
      }
    }
    return handled
  }

  @objc func scene(
    _ scene: UIScene,
    openURLContexts URLContexts: Set<UIOpenURLContext>
  ) -> Bool {
    var handled = false
    for context in URLContexts {
      if telemetryManager?.handleDeepLinkURL(context.url) == true {
        handled = true
      }
    }
    return handled
  }
}

/// Application delegate for Runner.
///
/// Note: `FlutterAppDelegate` inherits `UNUserNotificationCenterDelegate`
/// conformance via `FlutterAppLifeCycleProvider`, so notification delegate
/// callbacks are implemented with `override` directly on `AppDelegate`.
@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let telemetryManager = LocationTelemetryManager()
  private let voiceMediaManager = VoiceMediaManager()
  private lazy var sceneDeepLinkBridge = SceneDeepLinkBridge(
    telemetryManager: telemetryManager
  )

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    UNUserNotificationCenter.current().delegate = self
    if let launchURL = launchOptions?[.url] as? URL {
      telemetryManager.handleDeepLinkURL(launchURL, isColdLaunch: true)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  override func application(
    _ app: UIApplication,
    open url: URL,
    options: [UIApplication.OpenURLOptionsKey: Any] = [:]
  ) -> Bool {
    if telemetryManager.handleDeepLinkURL(url) {
      return true
    }
    return super.application(app, open: url, options: options)
  }

  // MARK: - UNUserNotificationCenterDelegate

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    if #available(iOS 14.0, *) {
      completionHandler([.banner, .list, .sound])
    } else {
      completionHandler([.alert, .sound])
    }
  }

  override func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let request = response.notification.request
    let isEmergency =
      (request.content.userInfo["lvleme_emergency"] as? Bool == true)
      || request.identifier.hasPrefix(LocationTelemetryManager.emergencyNotificationIdPrefix)
    if isEmergency {
      telemetryManager.stopEmergencyAlarm()
      telemetryManager.emitEmergencyAcked()
    }
    completionHandler()
  }

  // MARK: - FlutterImplicitEngineDelegate

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    if let deepLinkRegistrar = engineBridge.pluginRegistry.registrar(
      forPlugin: "LvLeMeDeepLinkBridge"
    ) {
      deepLinkRegistrar.addSceneDelegate(sceneDeepLinkBridge)
    }

    let messenger = engineBridge.applicationRegistrar.messenger()

    let methodChannel = FlutterMethodChannel(
      name: "top.lvleme/telemetry",
      binaryMessenger: messenger
    )
    methodChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "startGuard":
        if let args = call.arguments as? [String: Any],
           let profile = args["power_profile"] as? String {
          self.telemetryManager.setPowerProfile(profile)
        }
        let started = self.telemetryManager.startGuard()
        result(started)
      case "stopGuard":
        self.telemetryManager.stopGuard()
        result(true)
      case "setPowerProfile":
        let args = call.arguments as? [String: Any]
        let profile = args?["power_profile"] as? String ?? "adaptive"
        self.telemetryManager.setPowerProfile(profile)
        result(true)
      case "getDeviceTelemetry":
        result(self.telemetryManager.snapshotMap())
      case "getPermissionStatus":
        self.telemetryManager.getPermissionStatus { status in
          result(status)
        }
      case "requestPermissions":
        self.telemetryManager.requestPermissions()
        result(true)
      case "requestBackgroundLocation":
        self.telemetryManager.requestSinglePermission(permission: "backgroundLocation") { granted in
          result(granted)
        }
      case "requestSinglePermission":
        let args = call.arguments as? [String: Any]
        let permission = (args?["permission"] as? String) ?? (call.arguments as? String) ?? ""
        self.telemetryManager.requestSinglePermission(permission: permission) { granted in
          result(granted)
        }
      case "getInitialInviteCode":
        result(self.telemetryManager.consumeInitialInviteCode())
      case "clearHomeWidget":
        self.telemetryManager.clearHomeWidget()
        result(true)
      case "canUseFullScreenIntent":
        result(true)
      case "openFullScreenIntentSettings",
           "openUsageStatsSettings",
           "openBatteryOptimizationSettings":
        result(false)
      case "showNotification":
        let args = call.arguments as? [String: Any]
        let title = args?["title"] as? String ?? "绿了么"
        let body = args?["body"] as? String ?? ""
        self.telemetryManager.showLocalNotification(title: title, body: body)
        result(true)
      case "updateHomeWidget":
        let args = call.arguments as? [String: Any] ?? [:]
        self.telemetryManager.updateHomeWidget(args: args)
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let eventChannel = FlutterEventChannel(
      name: "top.lvleme/telemetry_events",
      binaryMessenger: messenger
    )
    eventChannel.setStreamHandler(telemetryManager)

    let emergencyChannel = FlutterMethodChannel(
      name: "top.lvleme/emergency",
      binaryMessenger: messenger
    )
    emergencyChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "triggerAlarm":
        let args = call.arguments as? [String: Any]
        let sender = args?["sender_name"] as? String ?? "另一半"
        let message = args?["message"] as? String ?? "请马上回复我！急事！"
        self.telemetryManager.triggerLocalEmergencyNotification(
          senderName: sender,
          message: message
        )
        result(true)
      case "stopAlarm":
        self.telemetryManager.stopEmergencyAlarm()
        result(true)
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let mediaChannel = FlutterMethodChannel(
      name: "top.lvleme/media",
      binaryMessenger: messenger
    )
    mediaChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else {
        result(nil)
        return
      }
      switch call.method {
      case "startRecording":
        result(self.voiceMediaManager.startRecording())
      case "startRecordingWithStatus":
        result(self.voiceMediaManager.startRecordingWithStatus())
      case "stopRecording":
        let args = call.arguments as? [String: Any]
        let cancel = (call.arguments as? Bool) ?? (args?["cancel"] as? Bool) ?? false
        self.voiceMediaManager.stopRecording(cancel: cancel) { payload in
          result(payload)
        }
      case "cancelRecording":
        self.voiceMediaManager.stopRecording(cancel: true) { _ in
          result(true)
        }
      case "playAudio":
        let args = call.arguments as? [String: Any]
        let audioB64 =
          (call.arguments as? String)
          ?? (args?["audio_b64"] as? String)
          ?? (args?["audioB64"] as? String)
          ?? ""
        if audioB64.isEmpty {
          result(false)
        } else {
          self.voiceMediaManager.playAudio(audioB64: audioB64) { ok in
            result(ok)
          }
        }
      case "stopAudio":
        result(self.voiceMediaManager.stopAudio())
      case "compressImage":
        let args = call.arguments as? [String: Any]
        let rawData: Data?
        if let typed = args?["bytes"] as? FlutterStandardTypedData {
          rawData = typed.data
        } else if let directData = args?["bytes"] as? Data {
          rawData = directData
        } else {
          rawData = nil
        }
        guard let inputBytes = rawData, !inputBytes.isEmpty else {
          result(nil)
          return
        }
        let maxDimension =
          (args?["max_dimension"] as? NSNumber)?.intValue
          ?? VoiceMediaManager.defaultImageMaxDimension
        let quality =
          (args?["quality"] as? NSNumber)?.intValue
          ?? VoiceMediaManager.defaultImageQuality
        let maxBytes =
          (args?["max_bytes"] as? NSNumber)?.intValue
          ?? VoiceMediaManager.defaultImageMaxBytes
        self.voiceMediaManager.compressImage(
          bytes: inputBytes,
          maxDimension: maxDimension,
          quality: quality,
          maxBytes: maxBytes
        ) { compressedData in
          if let data = compressedData {
            result(FlutterStandardTypedData(bytes: data))
          } else {
            result(nil)
          }
        }
      default:
        result(FlutterMethodNotImplemented)
      }
    }

    let mediaEventChannel = FlutterEventChannel(
      name: "top.lvleme/media_events",
      binaryMessenger: messenger
    )
    mediaEventChannel.setStreamHandler(voiceMediaManager)
  }
}
