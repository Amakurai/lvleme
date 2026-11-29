import CoreLocation
import CoreMotion
import Flutter
import Network
import UIKit
import UserNotifications

/// iOS compliant background location, motion activity, NWPathMonitor network
/// switch interval tracking, battery, heuristic unlock persistence, and
/// permission/notification/widget bridge wired to `top.lvleme/telemetry`.
final class LocationTelemetryManager: NSObject, CLLocationManagerDelegate, FlutterStreamHandler {

  private let locationManager = CLLocationManager()
  private let motionManager = CMMotionActivityManager()
  private let monitorQueue = DispatchQueue(label: "top.lvleme.network.monitor")
  private var pathMonitor: NWPathMonitor?

  private var eventSink: FlutterEventSink?
  private var lastLocation: CLLocation?
  private var lastMotion: String = "still"
  private var isWalkingWithPhone: Bool = false

  private var currentNetworkType: String = "wifi"
  private var currentNetworkLabel: String = "Wi-Fi"
  private var currentIsWifi: Bool = true

  private var unlockCountToday: Int = 0
  private var lastUnlockAtIso: String?
  private var networkIntervals: [[String: Any]] = []

  private let dayFormatter: DateFormatter = {
    let df = DateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    df.timeZone = TimeZone.current
    df.dateFormat = "yyyy-MM-dd"
    return df
  }()

  private let isoLocalFormatter: DateFormatter = {
    let df = DateFormatter()
    df.locale = Locale(identifier: "en_US_POSIX")
    df.timeZone = TimeZone.current
    df.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"
    return df
  }()

  override init() {
    super.init()
    locationManager.delegate = self
    locationManager.desiredAccuracy = kCLLocationAccuracyBest
    locationManager.distanceFilter = 20
    UIDevice.current.isBatteryMonitoringEnabled = true

    loadDailyPersistedState()
    startNetworkMonitor()

    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleProtectedDataAvailable),
      name: UIApplication.protectedDataDidBecomeAvailableNotification,
      object: nil
    )
    NotificationCenter.default.addObserver(
      self,
      selector: #selector(handleBatteryChange),
      name: UIDevice.batteryStateDidChangeNotification,
      object: nil
    )
  }

  deinit {
    pathMonitor?.cancel()
    NotificationCenter.default.removeObserver(self)
  }

  func requestPermissions() {
    locationManager.requestAlwaysAuthorization()
    UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
  }

  func startGuard() {
    locationManager.allowsBackgroundLocationUpdates = true
    locationManager.pausesLocationUpdatesAutomatically = false
    locationManager.startUpdatingLocation()
    locationManager.startMonitoringSignificantLocationChanges()

    if pathMonitor == nil {
      startNetworkMonitor()
    }

    if CMMotionActivityManager.isActivityAvailable() {
      motionManager.startActivityUpdates(to: .main) { [weak self] activity in
        guard let self = self, let act = activity else { return }
        if act.automotive {
          self.lastMotion = "driving"
          self.isWalkingWithPhone = false
        } else if act.cycling {
          self.lastMotion = "cycling"
          self.isWalkingWithPhone = false
        } else if act.walking || act.running {
          self.lastMotion = "walking"
          let walkingNow = UIApplication.shared.applicationState == .active
          let becameWalkingWithPhone = walkingNow && !self.isWalkingWithPhone
          self.isWalkingWithPhone = walkingNow
          if becameWalkingWithPhone {
            self.emitCurrentEvent(justUnlocked: false)
          }
        } else {
          self.lastMotion = "still"
          self.isWalkingWithPhone = false
        }
      }
    }
  }

  func stopGuard() {
    locationManager.stopUpdatingLocation()
    locationManager.stopMonitoringSignificantLocationChanges()
    motionManager.stopActivityUpdates()
    isWalkingWithPhone = false
  }

  func getPermissionStatus(completion: @escaping ([String: Bool]) -> Void) {
    let authStatus: CLAuthorizationStatus
    if #available(iOS 14.0, *) {
      authStatus = locationManager.authorizationStatus
    } else {
      authStatus = CLLocationManager.authorizationStatus()
    }
    let fineLocation = authStatus == .authorizedAlways || authStatus == .authorizedWhenInUse
    let backgroundLocation = authStatus == .authorizedAlways

    UNUserNotificationCenter.current().getNotificationSettings { settings in
      let notifications: Bool
      if #available(iOS 14.0, *) {
        notifications =
          settings.authorizationStatus == .authorized
          || settings.authorizationStatus == .provisional
          || settings.authorizationStatus == .ephemeral
      } else {
        notifications =
          settings.authorizationStatus == .authorized
          || settings.authorizationStatus == .provisional
      }

      let statusMap: [String: Bool] = [
        "fineLocation": fineLocation,
        "backgroundLocation": backgroundLocation,
        "notifications": notifications,
        "phoneState": false,
        "usageStats": false,
        "batteryOptimizationIgnored": true
      ]
      DispatchQueue.main.async {
        completion(statusMap)
      }
    }
  }

  func snapshotMap() -> [String: Any] {
    ensureCurrentDay()
    _ = recordNetworkTransition(label: currentNetworkLabel, isWifi: currentIsWifi)

    let pct = UIDevice.current.batteryLevel >= 0 ? Int(UIDevice.current.batteryLevel * 100) : 100
    let charging = UIDevice.current.batteryState == .charging || UIDevice.current.batteryState == .full
    let status: CLAuthorizationStatus
    if #available(iOS 14.0, *) {
      status = locationManager.authorizationStatus
    } else {
      status = CLLocationManager.authorizationStatus()
    }
    let hasLoc = status == .authorizedAlways || status == .authorizedWhenInUse

    var map: [String: Any] = [
      "device_model": UIDevice.current.model,
      "battery_pct": pct,
      "is_charging": charging,
      "network_type": currentNetworkType,
      "screen_time_minutes": 0,
      "unlock_count": unlockCountToday,
      "is_mock": false,
      "has_usage_permission": false,
      "has_location_permission": hasLoc,
      "app_usages": [],
      "network_intervals": networkIntervals,
      "is_walking_with_phone": isWalkingWithPhone
    ]
    if let unlockIso = lastUnlockAtIso {
      map["last_unlock_at"] = unlockIso
    }
    if let loc = lastLocation {
      map["lat"] = loc.coordinate.latitude
      map["lng"] = loc.coordinate.longitude
      map["speed_kmh"] = max(0, loc.speed) * 3.6
    }
    return map
  }

  func showLocalNotification(title: String, body: String) {
    let content = UNMutableNotificationContent()
    content.title = title.isEmpty ? "绿了么" : title
    content.body = body
    content.sound = .default
    let req = UNNotificationRequest(
      identifier: UUID().uuidString,
      content: content,
      trigger: nil
    )
    UNUserNotificationCenter.current().add(req)
  }

  func triggerLocalEmergencyNotification(senderName: String, message: String) {
    let content = UNMutableNotificationContent()
    content.title = "\(senderName) 正在紧急联系你！"
    content.body = message
    content.sound = .default
    let req = UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil)
    UNUserNotificationCenter.current().add(req)
  }

  /// Persists the latest partner widget payload in UserDefaults so iOS Dart calls
  /// succeed gracefully and remain ready for a WidgetKit extension.
  func updateHomeWidget(args: [String: Any]) {
    var payload: [String: Any] = [:]
    if let partnerName = args["partnerName"] as? String {
      payload["partnerName"] = partnerName
    }
    if let distanceText = args["distanceText"] as? String {
      payload["distanceText"] = distanceText
    }
    if let placeName = args["placeName"] as? String {
      payload["placeName"] = placeName
    }
    if let batteryPct = args["batteryPct"] as? Int {
      payload["batteryPct"] = batteryPct
    } else if let batteryNum = args["batteryPct"] as? NSNumber {
      payload["batteryPct"] = batteryNum.intValue
    }
    if let isCharging = args["isCharging"] as? Bool {
      payload["isCharging"] = isCharging
    }
    if let statusText = args["statusText"] as? String {
      payload["statusText"] = statusText
    }
    if let updatedTime = args["updatedTime"] as? String {
      payload["updatedTime"] = updatedTime
    }
    UserDefaults.standard.set(payload, forKey: Self.widgetSnapshotKey)
  }

  private func startNetworkMonitor() {
    pathMonitor?.cancel()
    let monitor = NWPathMonitor()
    monitor.pathUpdateHandler = { [weak self] path in
      guard let self = self else { return }
      let resolved: (type: String, label: String, isWifi: Bool)
      if path.status != .satisfied {
        resolved = ("offline", "离线", false)
      } else if path.usesInterfaceType(.wifi) {
        resolved = ("wifi", "Wi-Fi", true)
      } else if path.usesInterfaceType(.cellular) {
        resolved = ("mobile5g", "5G 流量", false)
      } else {
        resolved = ("wifi", "Wi-Fi", true)
      }

      DispatchQueue.main.async {
        self.currentNetworkType = resolved.type
        self.currentNetworkLabel = resolved.label
        self.currentIsWifi = resolved.isWifi
        let changed = self.recordNetworkTransition(
          label: resolved.label,
          isWifi: resolved.isWifi
        )
        if changed {
          self.emitCurrentEvent(justUnlocked: false)
        }
      }
    }
    monitor.start(queue: monitorQueue)
    pathMonitor = monitor
  }

  private func loadDailyPersistedState() {
    ensureCurrentDay()
    let defaults = UserDefaults.standard
    unlockCountToday = defaults.integer(forKey: Self.unlockCountKey)
    lastUnlockAtIso = defaults.string(forKey: Self.lastUnlockAtKey)
    if let data = defaults.data(forKey: Self.networkIntervalsKey),
       let parsed = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]] {
      networkIntervals = parsed
    } else {
      networkIntervals = []
    }
  }

  private func ensureCurrentDay(now: Date = Date()) {
    let today = dayFormatter.string(from: now)
    let defaults = UserDefaults.standard
    let storedDay = defaults.string(forKey: Self.dayKey)
    if storedDay != today {
      unlockCountToday = 0
      lastUnlockAtIso = nil
      networkIntervals = []
      defaults.set(today, forKey: Self.dayKey)
      defaults.set(0, forKey: Self.unlockCountKey)
      defaults.removeObject(forKey: Self.lastUnlockAtKey)
      defaults.removeObject(forKey: Self.networkIntervalsKey)
    }
  }

  @discardableResult
  private func recordNetworkTransition(label: String, isWifi: Bool, now: Date = Date()) -> Bool {
    ensureCurrentDay(now: now)
    let nowIso = isoLocalFormatter.string(from: now)
    let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
    let finalLabel = cleanLabel.isEmpty ? (isWifi ? "Wi-Fi" : "离线") : cleanLabel

    if networkIntervals.isEmpty {
      networkIntervals.append([
        "label": finalLabel,
        "start": nowIso,
        "end": nowIso,
        "is_wifi": isWifi
      ])
      persistNetworkIntervals()
      return true
    }

    let lastIdx = networkIntervals.count - 1
    let lastLabel = networkIntervals[lastIdx]["label"] as? String ?? ""
    let lastIsWifi = networkIntervals[lastIdx]["is_wifi"] as? Bool ?? false

    if lastLabel == finalLabel && lastIsWifi == isWifi {
      networkIntervals[lastIdx]["end"] = nowIso
      persistNetworkIntervals()
      return false
    }

    networkIntervals[lastIdx]["end"] = nowIso
    networkIntervals.append([
      "label": finalLabel,
      "start": nowIso,
      "end": nowIso,
      "is_wifi": isWifi
    ])
    if networkIntervals.count > Self.maxIntervalsPerDay {
      networkIntervals = Array(networkIntervals.suffix(Self.maxIntervalsPerDay))
    }
    persistNetworkIntervals()
    return true
  }

  private func persistNetworkIntervals() {
    if let data = try? JSONSerialization.data(withJSONObject: networkIntervals) {
      UserDefaults.standard.set(data, forKey: Self.networkIntervalsKey)
    }
  }

  @objc private func handleProtectedDataAvailable() {
    let now = Date()
    ensureCurrentDay(now: now)
    unlockCountToday += 1
    let iso = isoLocalFormatter.string(from: now)
    lastUnlockAtIso = iso
    let defaults = UserDefaults.standard
    defaults.set(unlockCountToday, forKey: Self.unlockCountKey)
    defaults.set(iso, forKey: Self.lastUnlockAtKey)
    emitCurrentEvent(justUnlocked: true)
  }

  @objc private func handleBatteryChange() {
    emitCurrentEvent(justUnlocked: false)
  }

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let latest = locations.last else { return }
    lastLocation = latest
    emitCurrentEvent(justUnlocked: false)
  }

  private func emitCurrentEvent(justUnlocked: Bool) {
    var data = snapshotMap()
    data["motion"] = isWalkingWithPhone ? "walking" : lastMotion
    data["just_unlocked"] = justUnlocked
    data["is_screen_on"] = UIApplication.shared.applicationState == .active
    eventSink?(data)
  }

  func onListen(withArguments arguments: Any?, eventSink events: @escaping FlutterEventSink) -> FlutterError? {
    self.eventSink = events
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    self.eventSink = nil
    return nil
  }

  private static let dayKey = "lvleme_daily_day_key"
  private static let unlockCountKey = "lvleme_daily_unlock_count"
  private static let lastUnlockAtKey = "lvleme_daily_last_unlock_at"
  private static let networkIntervalsKey = "lvleme_daily_network_intervals"
  private static let widgetSnapshotKey = "lvleme_home_widget_snapshot"
  private static let maxIntervalsPerDay = 200
}
