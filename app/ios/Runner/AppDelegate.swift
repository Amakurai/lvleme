import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let telemetryManager = LocationTelemetryManager()
  private let voiceMediaManager = VoiceMediaManager()

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)

    let messenger = engineBridge.applicationRegistrar.messenger()

    let methodChannel = FlutterMethodChannel(
      name: "top.lvleme/telemetry",
      binaryMessenger: messenger
    )
    methodChannel.setMethodCallHandler { [weak self] call, result in
      guard let self = self else { return }
      switch call.method {
      case "startGuard":
        if let args = call.arguments as? [String: Any],
           let profile = args["power_profile"] as? String {
          self.telemetryManager.setPowerProfile(profile)
        }
        self.telemetryManager.startGuard()
        result(true)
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
      case "requestPermissions", "requestBackgroundLocation":
        self.telemetryManager.requestPermissions()
        result(true)
      case "openUsageStatsSettings", "openBatteryOptimizationSettings":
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
      switch call.method {
      case "triggerAlarm":
        let args = call.arguments as? [String: Any]
        let sender = args?["sender_name"] as? String ?? "另一半"
        let message = args?["message"] as? String ?? "请马上回复我！急事！"
        self?.telemetryManager.triggerLocalEmergencyNotification(
          senderName: sender,
          message: message
        )
        result(true)
      case "stopAlarm":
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
      case "stopRecording":
        let args = call.arguments as? [String: Any]
        let cancel = (call.arguments as? Bool) ?? (args?["cancel"] as? Bool) ?? false
        result(self.voiceMediaManager.stopRecording(cancel: cancel))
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
          result(self.voiceMediaManager.playAudio(audioB64: audioB64))
        }
      case "stopAudio":
        result(self.voiceMediaManager.stopAudio())
      default:
        result(FlutterMethodNotImplemented)
      }
    }
  }
}
