import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private let telemetryManager = LocationTelemetryManager()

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
        self.telemetryManager.startGuard()
        result(true)
      case "stopGuard":
        self.telemetryManager.stopGuard()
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
  }
}
