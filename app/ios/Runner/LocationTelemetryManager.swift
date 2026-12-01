import AVFoundation
import AudioToolbox
import CoreLocation
import CoreMotion
import Darwin
import Flutter
import Network
import UIKit
import UserNotifications

/// iOS compliant background location, motion activity, NWPathMonitor network
/// switch interval tracking, battery, heuristic unlock persistence, deep-link
/// invite parsing, buffered event delivery, and emergency alert bridge wired to
/// `top.lvleme/telemetry`, `top.lvleme/telemetry_events`, and `top.lvleme/emergency`.
final class LocationTelemetryManager: NSObject, CLLocationManagerDelegate, FlutterStreamHandler {

  static let emergencyNotificationIdPrefix = "lvleme_emergency_"
  static let emergencyCategoryId = "lvleme_emergency_alert"

  private enum PendingLocationAuthTarget {
    case whenInUse
    case always
  }

  private let locationManager = CLLocationManager()
  private let motionManager = CMMotionActivityManager()
  private let monitorQueue = DispatchQueue(label: "top.lvleme.network.monitor")
  private var pathMonitor: NWPathMonitor?

  private var eventSink: FlutterEventSink?
  private var pendingEvents: [[String: Any]] = []
  private var isDrainingEvents: Bool = false

  private var pendingInitialInviteCode: String?
  private var isGuardRunning: Bool = false

  private var lastLocation: CLLocation?
  private var lastAccurateLocation: CLLocation?
  private var lastAccurateLocationAt: Date?
  private var lastIsMockLocation: Bool = false
  private var lastMotion: String = "still"
  private var powerProfile: String = "adaptive"
  private var isWalkingWithPhone: Bool = false

  private var lastReportedBatteryPct: Int = -1
  private var lastReportedCharging: Bool = false

  private var currentNetworkType: String = "offline"
  private var currentNetworkLabel: String = "离线"
  private var currentIsWifi: Bool = false
  private var hasInitialNetworkUpdate: Bool = false
  private var lastNetworkPersistAt: Date?

  private var unlockCountToday: Int = 0
  private var lastUnlockAtIso: String?
  private var networkIntervals: [[String: Any]] = []

  // Two-step location permission request tracking.
  private var pendingLocationAuthTarget: PendingLocationAuthTarget?
  private var pendingLocationAuthCompletions: [(Bool) -> Void] = []
  private var pendingAlwaysUpgradeRequested: Bool = false
  private var pendingLocationPromptPresented: Bool = false
  private var pendingLocationNoDialogWorkItem: DispatchWorkItem?
  private var pendingLocationTimeoutWorkItem: DispatchWorkItem?

  // Foreground emergency alarm playback & vibration state.
  private var emergencyAudioPlayer: AVAudioPlayer?
  private var emergencyVibrationTimer: Timer?
  private var emergencyAlarmStopWorkItem: DispatchWorkItem?
  private var didActivateEmergencyAudioSession: Bool = false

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

  private static let resolvedDeviceModel: String = {
    var systemInfo = utsname()
    uname(&systemInfo)
    let machineMirror = Mirror(reflecting: systemInfo.machine)
    let identifier = machineMirror.children.reduce(into: "") { result, element in
      guard let value = element.value as? Int8, value != 0 else { return }
      result.append(Character(UnicodeScalar(UInt8(bitPattern: value))))
    }.trimmingCharacters(in: .whitespacesAndNewlines)

    if identifier == "x86_64" || identifier == "arm64" || identifier == "i386" {
      if let simModel = ProcessInfo.processInfo.environment["SIMULATOR_MODEL_IDENTIFIER"],
         !simModel.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
        return simModel
      }
    }
    if !identifier.isEmpty {
      return identifier
    }
    return UIDevice.current.model
  }()

  override init() {
    super.init()
    locationManager.delegate = self
    powerProfile = UserDefaults.standard.string(forKey: Self.powerProfileKey) ?? "adaptive"
    UIDevice.current.isBatteryMonitoringEnabled = true
    lastReportedBatteryPct = currentBatteryPercent()
    lastReportedCharging = isBatteryCharging()
    applyAdaptiveLocationConfig()

    loadDailyPersistedState()
    startNetworkMonitor()

    let center = NotificationCenter.default
    center.addObserver(
      self,
      selector: #selector(handleProtectedDataAvailable),
      name: UIApplication.protectedDataDidBecomeAvailableNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(handleBatteryChange),
      name: UIDevice.batteryStateDidChangeNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(handleBatteryChange),
      name: UIDevice.batteryLevelDidChangeNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(handleAppWillResignActive),
      name: UIApplication.willResignActiveNotification,
      object: nil
    )
    center.addObserver(
      self,
      selector: #selector(handleAppDidBecomeActive),
      name: UIApplication.didBecomeActiveNotification,
      object: nil
    )
  }

  deinit {
    pathMonitor?.cancel()
    stopEmergencyAudioAndVibration()
    locationManager.stopUpdatingLocation()
    locationManager.stopMonitoringSignificantLocationChanges()
    motionManager.stopActivityUpdates()
    pendingLocationNoDialogWorkItem?.cancel()
    pendingLocationTimeoutWorkItem?.cancel()
    NotificationCenter.default.removeObserver(self)
  }

  // MARK: - Deep Link Parsing & Invite Code Delivery

  static func parseInviteCode(from url: URL) -> String? {
    guard url.scheme?.lowercased() == "lvleme" else { return nil }
    let host = url.host?.lowercased() ?? ""
    let path = url.path.lowercased()
    guard host == "pair" || path == "/pair" || path == "pair" else { return nil }
    guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
          let rawCode = components.queryItems?.first(where: { $0.name.lowercased() == "code" })?.value else {
      return nil
    }
    let normalized = rawCode
      .trimmingCharacters(in: .whitespacesAndNewlines)
      .uppercased()
    guard normalized.unicodeScalars.count == 6,
          normalized.unicodeScalars.allSatisfy({
            (0x41...0x5A).contains($0.value) || (0x30...0x39).contains($0.value)
          }) else {
      return nil
    }
    return normalized
  }

  @discardableResult
  func handleDeepLinkURL(_ url: URL, isColdLaunch: Bool = false) -> Bool {
    guard let code = Self.parseInviteCode(from: url) else {
      return false
    }
    runOnMain { [weak self] in
      guard let self = self else { return }
      if isColdLaunch || self.eventSink == nil {
        self.pendingInitialInviteCode = code
        // Avoid pushing consecutive duplicate invite_code entries into the cold buffer.
        if let lastCode = self.pendingEvents.last?["invite_code"] as? String, lastCode == code {
          return
        }
      }
      self.enqueueOrEmitEvent(["invite_code": code])
    }
    return true
  }

  func consumeInitialInviteCode() -> String? {
    guard let code = pendingInitialInviteCode else { return nil }
    pendingInitialInviteCode = nil
    pendingEvents.removeAll { ($0["invite_code"] as? String) == code }
    return code
  }

  // MARK: - Permissions

  func requestPermissions() {
    runOnMain { [weak self] in
      guard let self = self else { return }
      let status = self.currentLocationAuthorizationStatus()
      switch status {
      case .notDetermined:
        self.locationManager.requestWhenInUseAuthorization()
      case .authorizedWhenInUse:
        self.locationManager.requestAlwaysAuthorization()
      default:
        break
      }
      UNUserNotificationCenter.current().requestAuthorization(
        options: [.alert, .sound, .badge]
      ) { _, _ in }
    }
  }

  func requestSinglePermission(permission: String, completion: @escaping (Bool) -> Void) {
    runOnMain { [weak self] in
      guard let self = self else {
        completion(false)
        return
      }
      switch permission {
      case "fineLocation":
        let status = self.currentLocationAuthorizationStatus()
        switch status {
        case .authorizedAlways, .authorizedWhenInUse:
          completion(true)
        case .denied, .restricted:
          completion(false)
        case .notDetermined:
          self.enqueueLocationAuthRequest(target: .whenInUse, completion: completion)
          self.locationManager.requestWhenInUseAuthorization()
        @unknown default:
          completion(false)
        }

      case "backgroundLocation":
        let status = self.currentLocationAuthorizationStatus()
        switch status {
        case .authorizedAlways:
          completion(true)
        case .denied, .restricted:
          completion(false)
        case .notDetermined:
          // Step 1 of two-step iOS location authorization: request WhenInUse first,
          // then automatically upgrade to Always inside locationManagerDidChangeAuthorization.
          self.enqueueLocationAuthRequest(target: .always, completion: completion)
          self.pendingAlwaysUpgradeRequested = false
          self.locationManager.requestWhenInUseAuthorization()
        case .authorizedWhenInUse:
          self.enqueueLocationAuthRequest(target: .always, completion: completion)
          self.initiateAlwaysUpgradePrompt()
        @unknown default:
          completion(false)
        }

      case "notifications":
        UNUserNotificationCenter.current().requestAuthorization(
          options: [.alert, .sound, .badge]
        ) { granted, _ in
          DispatchQueue.main.async {
            completion(granted)
          }
        }

      case "activityRecognition":
        guard CMMotionActivityManager.isActivityAvailable() else {
          completion(false)
          return
        }
        switch CMMotionActivityManager.authorizationStatus() {
        case .authorized:
          if self.isGuardRunning {
            self.startMotionUpdatesIfAuthorized()
          }
          completion(true)
        case .denied, .restricted:
          completion(false)
        case .notDetermined:
          let now = Date()
          self.motionManager.queryActivityStarting(
            from: now.addingTimeInterval(-60),
            to: now,
            to: .main
          ) { [weak self] _, _ in
            let granted = CMMotionActivityManager.authorizationStatus() == .authorized
            if granted, let self = self, self.isGuardRunning {
              self.startMotionUpdatesIfAuthorized()
            }
            completion(granted)
          }
        @unknown default:
          completion(false)
        }

      case "phoneState":
        completion(false)

      default:
        completion(false)
      }
    }
  }

  private func enqueueLocationAuthRequest(
    target: PendingLocationAuthTarget,
    completion: @escaping (Bool) -> Void
  ) {
    if pendingLocationAuthTarget == nil || target == .always {
      pendingLocationAuthTarget = target
    }
    pendingLocationAuthCompletions.append(completion)

    pendingLocationTimeoutWorkItem?.cancel()
    let timeout = DispatchWorkItem { [weak self] in
      guard let self = self else { return }
      let granted = self.isTargetLocationAuthSatisfied(self.pendingLocationAuthTarget)
      self.resolvePendingLocationAuth(granted: granted)
    }
    pendingLocationTimeoutWorkItem = timeout
    DispatchQueue.main.asyncAfter(deadline: .now() + 30.0, execute: timeout)
  }

  private func initiateAlwaysUpgradePrompt() {
    pendingAlwaysUpgradeRequested = true
    pendingLocationPromptPresented = false
    locationManager.requestAlwaysAuthorization()

    // On iOS 13+, calling requestAlwaysAuthorization() a second time after the user
    // already declined or kept WhenInUse does not display any system alert and does not
    // invoke locationManagerDidChangeAuthorization. If the app does not resign active
    // within 0.85s, resolve immediately so the Flutter call never stalls.
    pendingLocationNoDialogWorkItem?.cancel()
    let noDialogCheck = DispatchWorkItem { [weak self] in
      guard let self = self,
            self.pendingLocationAuthTarget == .always,
            !self.pendingLocationPromptPresented else {
        return
      }
      let granted = self.currentLocationAuthorizationStatus() == .authorizedAlways
      self.resolvePendingLocationAuth(granted: granted)
    }
    pendingLocationNoDialogWorkItem = noDialogCheck
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.85, execute: noDialogCheck)
  }

  private func isTargetLocationAuthSatisfied(_ target: PendingLocationAuthTarget?) -> Bool {
    let status = currentLocationAuthorizationStatus()
    switch target {
    case .always:
      return status == .authorizedAlways
    case .whenInUse:
      return status == .authorizedAlways || status == .authorizedWhenInUse
    case .none:
      return false
    }
  }

  private func resolvePendingLocationAuth(granted: Bool) {
    pendingLocationNoDialogWorkItem?.cancel()
    pendingLocationNoDialogWorkItem = nil
    pendingLocationTimeoutWorkItem?.cancel()
    pendingLocationTimeoutWorkItem = nil
    pendingLocationAuthTarget = nil
    pendingAlwaysUpgradeRequested = false
    pendingLocationPromptPresented = false

    let callbacks = pendingLocationAuthCompletions
    pendingLocationAuthCompletions.removeAll()
    for callback in callbacks {
      callback(granted)
    }
  }

  private func currentLocationAuthorizationStatus() -> CLAuthorizationStatus {
    if #available(iOS 14.0, *) {
      return locationManager.authorizationStatus
    } else {
      return CLLocationManager.authorizationStatus()
    }
  }

  @objc private func handleAppWillResignActive() {
    if pendingLocationAuthTarget == .always && pendingAlwaysUpgradeRequested {
      pendingLocationPromptPresented = true
      pendingLocationNoDialogWorkItem?.cancel()
      pendingLocationNoDialogWorkItem = nil
    }
  }

  @objc private func handleAppDidBecomeActive() {
    if pendingLocationAuthTarget == .always && pendingAlwaysUpgradeRequested && pendingLocationPromptPresented {
      DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
        guard let self = self, self.pendingLocationAuthTarget == .always else { return }
        let granted = self.currentLocationAuthorizationStatus() == .authorizedAlways
        self.resolvePendingLocationAuth(granted: granted)
      }
    }
  }

  // MARK: - Power Profile & Background Guard

  func setPowerProfile(_ profile: String) {
    let normalized: String
    switch profile {
    case "powerSaver", "highAccuracy", "adaptive":
      normalized = profile
    default:
      normalized = "adaptive"
    }
    powerProfile = normalized
    UserDefaults.standard.set(normalized, forKey: Self.powerProfileKey)
    applyAdaptiveLocationConfig()
  }

  private func currentBatteryPercent() -> Int {
    let level = UIDevice.current.batteryLevel
    return level >= 0 ? Int((level * 100).rounded()) : 100
  }

  private func isBatteryCharging() -> Bool {
    let state = UIDevice.current.batteryState
    return state == .charging || state == .full
  }

  private func applyAdaptiveLocationConfig() {
    let pct = currentBatteryPercent()
    let charging = isBatteryCharging()
    let isLowBattery = pct > 0 && pct <= 15 && !charging

    if powerProfile == "powerSaver" || isLowBattery {
      locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
      locationManager.distanceFilter = 90
      return
    }
    if powerProfile == "highAccuracy" {
      locationManager.desiredAccuracy = kCLLocationAccuracyBest
      locationManager.distanceFilter = 10
      return
    }

    // Adaptive default: scale accuracy and distance filter by motion mode.
    switch lastMotion {
    case "driving":
      locationManager.desiredAccuracy = kCLLocationAccuracyBest
      locationManager.distanceFilter = 20
    case "cycling", "walking":
      locationManager.desiredAccuracy = kCLLocationAccuracyNearestTenMeters
      locationManager.distanceFilter = 18
    default:
      locationManager.desiredAccuracy = kCLLocationAccuracyHundredMeters
      locationManager.distanceFilter = 60
    }
  }

  @discardableResult
  func startGuard() -> Bool {
    let status = currentLocationAuthorizationStatus()
    let hasLoc = status == .authorizedAlways || status == .authorizedWhenInUse
    guard hasLoc else {
      runOnMain { [weak self] in
        guard let self = self else { return }
        self.isGuardRunning = false
        self.locationManager.allowsBackgroundLocationUpdates = false
        self.locationManager.stopUpdatingLocation()
        self.locationManager.stopMonitoringSignificantLocationChanges()
      }
      return false
    }

    runOnMain { [weak self] in
      guard let self = self else { return }
      self.isGuardRunning = true
      self.locationManager.allowsBackgroundLocationUpdates = true
      self.locationManager.pausesLocationUpdatesAutomatically = false
      self.applyAdaptiveLocationConfig()
      self.locationManager.startUpdatingLocation()
      self.locationManager.startMonitoringSignificantLocationChanges()

      if self.pathMonitor == nil {
        self.startNetworkMonitor()
      }

      self.startMotionUpdatesIfAuthorized()
    }
    return true
  }

  private func startMotionUpdatesIfAuthorized() {
    guard CMMotionActivityManager.isActivityAvailable(),
          CMMotionActivityManager.authorizationStatus() == .authorized else {
      return
    }
    motionManager.startActivityUpdates(to: .main) { [weak self] activity in
      guard let self = self, let act = activity else { return }
      let previousMotion = self.lastMotion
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
      if self.lastMotion != previousMotion {
        self.applyAdaptiveLocationConfig()
      }
    }
  }

  func stopGuard() {
    runOnMain { [weak self] in
      guard let self = self else { return }
      self.isGuardRunning = false
      self.locationManager.allowsBackgroundLocationUpdates = false
      self.locationManager.stopUpdatingLocation()
      self.locationManager.stopMonitoringSignificantLocationChanges()
      self.motionManager.stopActivityUpdates()
      self.isWalkingWithPhone = false
    }
  }

  func getPermissionStatus(completion: @escaping ([String: Bool]) -> Void) {
    let authStatus = currentLocationAuthorizationStatus()
    let fineLocation = authStatus == .authorizedAlways || authStatus == .authorizedWhenInUse
    let backgroundLocation = authStatus == .authorizedAlways
    let activityRecognition =
      CMMotionActivityManager.isActivityAvailable()
      && CMMotionActivityManager.authorizationStatus() == .authorized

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
        "activityRecognition": activityRecognition,
        "phoneState": false,
        "usageStats": false,
        "batteryOptimizationIgnored": true
      ]
      DispatchQueue.main.async {
        completion(statusMap)
      }
    }
  }

  /// Returns a read-only telemetry snapshot without synchronously rewriting
  /// UserDefaults on every polling call.
  func snapshotMap() -> [String: Any] {
    let now = Date()
    ensureCurrentDay(now: now)

    var intervalsSnapshot = networkIntervals
    if !intervalsSnapshot.isEmpty {
      intervalsSnapshot[intervalsSnapshot.count - 1]["end"] = isoLocalFormatter.string(from: now)
    }

    let pct = currentBatteryPercent()
    let charging = isBatteryCharging()
    let status = currentLocationAuthorizationStatus()
    let hasLoc = status == .authorizedAlways || status == .authorizedWhenInUse
    let hasBgLoc = status == .authorizedAlways

    let candidateLoc = lastLocation ?? (hasLoc ? locationManager.location : nil)
    let validLoc: CLLocation? = (candidateLoc?.horizontalAccuracy ?? -1) >= 0 ? candidateLoc : nil

    var isMock = lastIsMockLocation
    if let loc = validLoc, #available(iOS 15.0, *) {
      isMock = loc.sourceInformation?.isSimulatedBySoftware ?? lastIsMockLocation
    }

    var map: [String: Any] = [
      "device_model": Self.resolvedDeviceModel,
      "battery_pct": pct,
      "is_charging": charging,
      "network_type": currentNetworkType,
      "screen_time_minutes": 0,
      "unlock_count": unlockCountToday,
      "is_mock": isMock,
      "has_usage_permission": false,
      "has_location_permission": hasLoc,
      "has_background_location_permission": hasBgLoc,
      "app_usages": [],
      "network_intervals": intervalsSnapshot,
      "is_walking_with_phone": isWalkingWithPhone
    ]
    if let unlockIso = lastUnlockAtIso {
      map["last_unlock_at"] = unlockIso
    }
    if let loc = validLoc {
      map["lat"] = loc.coordinate.latitude
      map["lng"] = loc.coordinate.longitude
      map["speed_kmh"] = max(0, loc.speed) * 3.6
    }
    return map
  }

  // MARK: - Local Notifications & Emergency Alert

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
    content.categoryIdentifier = Self.emergencyCategoryId
    content.userInfo = [
      "lvleme_emergency": true,
      "sender_name": senderName,
      "message": message
    ]
    if #available(iOS 15.0, *) {
      content.interruptionLevel = .timeSensitive
    }
    let req = UNNotificationRequest(
      identifier: "\(Self.emergencyNotificationIdPrefix)\(UUID().uuidString)",
      content: content,
      trigger: nil
    )
    UNUserNotificationCenter.current().add(req)

    runOnMain { [weak self] in
      guard let self = self else { return }
      if UIApplication.shared.applicationState == .active {
        self.startForegroundEmergencyAlert()
      }
    }
  }

  func stopEmergencyAlarm() {
    runOnMain { [weak self] in
      self?.stopEmergencyAudioAndVibration()
    }

    let center = UNUserNotificationCenter.current()
    center.getPendingNotificationRequests { requests in
      let ids = requests.compactMap { req -> String? in
        let isEmergency =
          req.identifier.hasPrefix(Self.emergencyNotificationIdPrefix)
          || (req.content.userInfo["lvleme_emergency"] as? Bool == true)
        return isEmergency ? req.identifier : nil
      }
      if !ids.isEmpty {
        center.removePendingNotificationRequests(withIdentifiers: ids)
      }
    }
    center.getDeliveredNotifications { notifications in
      let ids = notifications.compactMap { notif -> String? in
        let req = notif.request
        let isEmergency =
          req.identifier.hasPrefix(Self.emergencyNotificationIdPrefix)
          || (req.content.userInfo["lvleme_emergency"] as? Bool == true)
        return isEmergency ? req.identifier : nil
      }
      if !ids.isEmpty {
        center.removeDeliveredNotifications(withIdentifiers: ids)
      }
    }
  }

  func emitEmergencyAcked() {
    enqueueOrEmitEvent(["emergency_acked": true])
  }

  private func startForegroundEmergencyAlert() {
    stopEmergencyAudioAndVibration()

    let session = AVAudioSession.sharedInstance()
    do {
      try session.setCategory(.playback, mode: .default, options: [.duckOthers])
      try session.setActive(true)
      didActivateEmergencyAudioSession = true

      let wavData = Self.synthesizeEmergencyChimeWav()
      let player = try AVAudioPlayer(data: wavData)
      player.numberOfLoops = -1
      player.volume = 1.0
      if player.prepareToPlay(), player.play() {
        emergencyAudioPlayer = player
      } else {
        AudioServicesPlayAlertSound(1005)
      }
    } catch {
      AudioServicesPlayAlertSound(1005)
    }

    AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
    emergencyVibrationTimer = Timer.scheduledTimer(
      withTimeInterval: 1.2,
      repeats: true
    ) { [weak self] _ in
      guard self != nil else { return }
      AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
    }

    let autoStop = DispatchWorkItem { [weak self] in
      self?.stopEmergencyAudioAndVibration()
    }
    emergencyAlarmStopWorkItem = autoStop
    DispatchQueue.main.asyncAfter(deadline: .now() + 60.0, execute: autoStop)
  }

  private func stopEmergencyAudioAndVibration() {
    emergencyAlarmStopWorkItem?.cancel()
    emergencyAlarmStopWorkItem = nil

    emergencyVibrationTimer?.invalidate()
    emergencyVibrationTimer = nil

    if let player = emergencyAudioPlayer {
      if player.isPlaying {
        player.stop()
      }
      emergencyAudioPlayer = nil
    }

    if didActivateEmergencyAudioSession {
      didActivateEmergencyAudioSession = false
      try? AVAudioSession.sharedInstance().setActive(
        false,
        options: .notifyOthersOnDeactivation
      )
    }
  }

  /// Generates a lightweight 16-bit mono PCM WAV urgent dual-tone chime in memory
  /// so foreground emergency alerts work offline without bundled audio assets.
  private static func synthesizeEmergencyChimeWav() -> Data {
    let sampleRate: UInt32 = 16000
    let durationSec: Double = 1.2
    let sampleCount = Int(Double(sampleRate) * durationSec)
    let dataSize = UInt32(sampleCount * 2)
    let fileSize = 36 + dataSize

    var wav = Data(capacity: Int(44 + dataSize))
    func appendLE<T: FixedWidthInteger>(_ value: T) {
      var little = value.littleEndian
      withUnsafeBytes(of: &little) { wav.append(contentsOf: $0) }
    }

    wav.append(contentsOf: "RIFF".utf8)
    appendLE(fileSize)
    wav.append(contentsOf: "WAVE".utf8)
    wav.append(contentsOf: "fmt ".utf8)
    appendLE(UInt32(16))        // PCM fmt chunk size
    appendLE(UInt16(1))         // AudioFormat = PCM
    appendLE(UInt16(1))         // NumChannels = 1
    appendLE(sampleRate)        // SampleRate
    appendLE(sampleRate * 2)    // ByteRate
    appendLE(UInt16(2))         // BlockAlign
    appendLE(UInt16(16))        // BitsPerSample
    wav.append(contentsOf: "data".utf8)
    appendLE(dataSize)

    let twoPi = 2.0 * Double.pi
    for i in 0..<sampleCount {
      let t = Double(i) / Double(sampleRate)
      let sampleValue: Double
      if t < 0.22 {
        sampleValue = sin(twoPi * 880.0 * t)
      } else if t >= 0.30 && t < 0.52 {
        sampleValue = sin(twoPi * 1174.66 * t)
      } else if t >= 0.60 && t < 0.82 {
        sampleValue = sin(twoPi * 880.0 * t)
      } else {
        sampleValue = 0.0
      }
      let scaled = Int16(max(-1.0, min(1.0, sampleValue * 0.65)) * Double(Int16.max))
      appendLE(scaled)
    }
    return wav
  }

  // MARK: - Home Widget Storage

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

  func clearHomeWidget() {
    UserDefaults.standard.removeObject(forKey: Self.widgetSnapshotKey)
  }

  // MARK: - Network Monitoring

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
        resolved = ("mobile", "蜂窝网络", false)
      } else if path.usesInterfaceType(.wiredEthernet) {
        resolved = ("wired", "有线网络", false)
      } else {
        resolved = ("other", "其他网络", false)
      }

      DispatchQueue.main.async {
        let wasInitialized = self.hasInitialNetworkUpdate
        let typeChanged = self.currentNetworkType != resolved.type
        self.hasInitialNetworkUpdate = true
        self.currentNetworkType = resolved.type
        self.currentNetworkLabel = resolved.label
        self.currentIsWifi = resolved.isWifi
        let intervalChanged = self.recordNetworkTransition(
          label: resolved.label,
          isWifi: resolved.isWifi
        )
        if wasInitialized && (typeChanged || intervalChanged) {
          self.emitCurrentEvent(justUnlocked: false)
        }
      }
    }
    monitor.start(queue: monitorQueue)
    pathMonitor = monitor
  }

  // MARK: - Daily Persisted State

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
      lastNetworkPersistAt = nil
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
      persistNetworkIntervals(now: now)
      return true
    }

    let lastIdx = networkIntervals.count - 1
    let lastLabel = networkIntervals[lastIdx]["label"] as? String ?? ""
    let lastIsWifi = networkIntervals[lastIdx]["is_wifi"] as? Bool ?? false

    if lastLabel == finalLabel && lastIsWifi == isWifi {
      networkIntervals[lastIdx]["end"] = nowIso
      if lastNetworkPersistAt == nil || now.timeIntervalSince(lastNetworkPersistAt!) >= 60 {
        persistNetworkIntervals(now: now)
      }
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
    persistNetworkIntervals(now: now)
    return true
  }

  private func persistNetworkIntervals(now: Date = Date()) {
    if let data = try? JSONSerialization.data(withJSONObject: networkIntervals) {
      UserDefaults.standard.set(data, forKey: Self.networkIntervalsKey)
      lastNetworkPersistAt = now
    }
  }

  // MARK: - Device Event Observers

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
    applyAdaptiveLocationConfig()
    let pct = currentBatteryPercent()
    let charging = isBatteryCharging()
    if pct != lastReportedBatteryPct || charging != lastReportedCharging {
      lastReportedBatteryPct = pct
      lastReportedCharging = charging
      emitCurrentEvent(justUnlocked: false)
    }
  }

  // MARK: - CLLocationManagerDelegate

  func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
    guard let latest = locations.last(where: { $0.horizontalAccuracy >= 0 }) else {
      return
    }
    guard latest.horizontalAccuracy >= 0 else { return }

    let now = Date()
    if latest.horizontalAccuracy > 120 {
      if let prevGood = lastAccurateLocation,
         let prevAt = lastAccurateLocationAt,
         now.timeIntervalSince(prevAt) < 180,
         prevGood.horizontalAccuracy <= 60 {
        return
      }
    }
    if latest.horizontalAccuracy <= 60 {
      lastAccurateLocation = latest
      lastAccurateLocationAt = now
    }
    if #available(iOS 15.0, *) {
      lastIsMockLocation = latest.sourceInformation?.isSimulatedBySoftware ?? false
    } else {
      lastIsMockLocation = false
    }
    lastLocation = latest
    emitCurrentEvent(justUnlocked: false)
  }

  func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
    handleLocationAuthorizationChange()
  }

  func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
    guard let clError = error as? CLError else { return }
    switch clError.code {
    case .denied:
      locationManager.allowsBackgroundLocationUpdates = false
      locationManager.stopUpdatingLocation()
      resolvePendingLocationAuth(granted: false)
    case .locationUnknown:
      // Transient fix failure while CoreLocation continues acquiring a signal.
      break
    default:
      break
    }
  }

  private func handleLocationAuthorizationChange() {
    let status = currentLocationAuthorizationStatus()
    switch status {
    case .authorizedAlways:
      resolvePendingLocationAuth(granted: true)
      if isGuardRunning {
        locationManager.allowsBackgroundLocationUpdates = true
        applyAdaptiveLocationConfig()
        locationManager.startUpdatingLocation()
        locationManager.startMonitoringSignificantLocationChanges()
      }
    case .authorizedWhenInUse:
      if pendingLocationAuthTarget == .whenInUse {
        resolvePendingLocationAuth(granted: true)
      } else if pendingLocationAuthTarget == .always && !pendingAlwaysUpgradeRequested {
        // Complete step 2 of two-step authorization now that WhenInUse is granted.
        initiateAlwaysUpgradePrompt()
      }
      if isGuardRunning {
        locationManager.allowsBackgroundLocationUpdates = true
        applyAdaptiveLocationConfig()
        locationManager.startUpdatingLocation()
        locationManager.startMonitoringSignificantLocationChanges()
      }
    case .denied, .restricted:
      locationManager.allowsBackgroundLocationUpdates = false
      locationManager.stopUpdatingLocation()
      resolvePendingLocationAuth(granted: false)
    case .notDetermined:
      break
    @unknown default:
      break
    }

    emitCurrentEvent(justUnlocked: false)
  }

  // MARK: - Buffered Event Delivery (FlutterStreamHandler)

  private func emitCurrentEvent(justUnlocked: Bool) {
    runOnMain { [weak self] in
      guard let self = self else { return }
      var data = self.snapshotMap()
      data["motion"] = self.isWalkingWithPhone ? "walking" : self.lastMotion
      data["power_tier"] = self.powerProfile
      data["just_unlocked"] = justUnlocked
      data["is_screen_on"] = UIApplication.shared.applicationState == .active
      self.enqueueOrEmitEvent(data)
    }
  }

  private func enqueueOrEmitEvent(_ payload: [String: Any]) {
    runOnMain { [weak self] in
      guard let self = self else { return }
      if let sink = self.eventSink, !self.isDrainingEvents {
        sink(payload)
      } else {
        self.appendPendingEvent(payload)
      }
    }
  }

  private func appendPendingEvent(_ payload: [String: Any]) {
    if pendingEvents.count >= Self.maxBufferedEvents {
      if let dropIndex = pendingEvents.firstIndex(where: { !Self.isPriorityEvent($0) }) {
        pendingEvents.remove(at: dropIndex)
      } else {
        pendingEvents.removeFirst()
      }
    }
    pendingEvents.append(payload)
  }

  private static func isPriorityEvent(_ payload: [String: Any]) -> Bool {
    return payload["emergency_acked"] != nil || payload["invite_code"] != nil
  }

  func onListen(
    withArguments arguments: Any?,
    eventSink events: @escaping FlutterEventSink
  ) -> FlutterError? {
    self.eventSink = events
    guard !pendingEvents.isEmpty else {
      isDrainingEvents = false
      return nil
    }
    isDrainingEvents = true
    DispatchQueue.main.async { [weak self] in
      guard let self = self else { return }
      while !self.pendingEvents.isEmpty, let sink = self.eventSink {
        let next = self.pendingEvents.removeFirst()
        if let deliveredCode = next["invite_code"] as? String,
           deliveredCode == self.pendingInitialInviteCode {
          self.pendingInitialInviteCode = nil
        }
        sink(next)
      }
      self.isDrainingEvents = false
    }
    return nil
  }

  func onCancel(withArguments arguments: Any?) -> FlutterError? {
    self.eventSink = nil
    self.isDrainingEvents = false
    return nil
  }

  private func runOnMain(_ block: @escaping () -> Void) {
    if Thread.isMainThread {
      block()
    } else {
      DispatchQueue.main.async(execute: block)
    }
  }

  private static let dayKey = "lvleme_daily_day_key"
  private static let unlockCountKey = "lvleme_daily_unlock_count"
  private static let lastUnlockAtKey = "lvleme_daily_last_unlock_at"
  private static let networkIntervalsKey = "lvleme_daily_network_intervals"
  private static let widgetSnapshotKey = "lvleme_home_widget_snapshot"
  private static let powerProfileKey = "lvleme_location_power_profile"
  private static let maxIntervalsPerDay = 200
  private static let maxBufferedEvents = 40
}
