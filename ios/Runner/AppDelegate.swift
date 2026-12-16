import AuthenticationServices
import CoreMotion
import Flutter
import Network
import UIKit
import os

@main
@objc class AppDelegate: FlutterAppDelegate {
  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    GeneratedPluginRegistrant.register(with: self)
    if let registrar = self.registrar(forPlugin: "DevFriendDeviceBridge") {
      DeviceBridge.register(with: registrar)
    }
    if let registrar = self.registrar(forPlugin: "DevFriendAuthBrowserBridge") {
      AuthBrowserBridge.register(with: registrar)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }
}

/// Channel `devfriend/device` (contract: lib/core/platform/contracts/device_source.dart).
/// iOS exposes fewer values than Android: anything iOS does not provide to ordinary apps is returned as
/// `unavailable`/`restricted` with the reason. Public APIs only.
final class DeviceBridge: NSObject, FlutterPlugin {
  private let queue = DispatchQueue(label: "devfriend.device", qos: .userInitiated)
  private let pathMonitor = NWPathMonitor()
  private var lastPath: NWPath?  // read and written on `queue` only

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "devfriend/device", binaryMessenger: registrar.messenger())
    let instance = DeviceBridge()
    registrar.addMethodCallDelegate(instance, channel: channel)
    instance.pathMonitor.pathUpdateHandler = { [weak instance] path in instance?.lastPath = path }
    instance.pathMonitor.start(queue: instance.queue)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    switch call.method {
    case "snapshot":
      let ids = call.arguments as? [String] ?? []
      let ui = UiValues.read()  // UIKit values on the main thread
      queue.async {
        let out = self.snapshot(ids, ui)
        DispatchQueue.main.async { result(out) }
      }
    case "installedApps":
      result([ownApp()])
    case "openSettings":
      let args = call.arguments as? [String: Any]
      let target = args?["target"] as? String ?? ""
      openSettings(target, result: result)
    case "sensors":
      result(sensors())
    default:
      result(FlutterMethodNotImplemented)
    }
  }

  // MARK: - field helpers

  private func f(_ key: String, _ label: String, _ value: Any?, unit: String? = nil, source: String = "system",
                 sensitive: Bool = false, note: String? = nil) -> [String: Any] {
    var m: [String: Any] = ["key": key, "label": label, "sensitive": sensitive]
    if let v = value {
      m["value"] = v
      m["source"] = source
      if let n = note { m["note"] = n }
    } else {
      m["source"] = "unavailable"
      m["note"] = note ?? "Not reported by iOS"
    }
    if let u = unit { m["unit"] = u }
    return m
  }

  private func unavailable(_ key: String, _ label: String, _ note: String, unit: String? = nil) -> [String: Any] {
    return f(key, label, nil, unit: unit, note: note)
  }

  private func restricted(_ key: String, _ label: String, _ note: String, sensitive: Bool = true) -> [String: Any] {
    return ["key": key, "label": label, "source": "restricted", "sensitive": sensitive, "note": note]
  }

  // MARK: - snapshot

  private func snapshot(_ ids: [String], _ ui: UiValues) -> [String: Any] {
    var out: [String: Any] = [:]
    for id in ids {
      switch id {
      case "system": out[id] = system(ui)
      case "memory": out[id] = memory()
      case "storage": out[id] = storage()
      case "battery": out[id] = battery(ui)
      case "cpu": out[id] = cpu()
      case "network": out[id] = network()
      case "display": out[id] = display(ui)
      case "identifiers": out[id] = identifiers()
      case "developer": out[id] = developer()
      case "updates": out[id] = updates(ui)
      default: out[id] = [[String: Any]]()
      }
    }
    return out
  }

  private func machineIdentifier() -> String? {
    var sys = utsname()
    uname(&sys)
    let id = withUnsafePointer(to: &sys.machine) { ptr in
      ptr.withMemoryRebound(to: CChar.self, capacity: 1) { String(cString: $0) }
    }
    return id.isEmpty ? nil : id
  }

  private func system(_ ui: UiValues) -> [[String: Any]] {
    let info = Bundle.main.infoDictionary ?? [:]
    let version = info["CFBundleShortVersionString"] as? String
    let build = info["CFBundleVersion"] as? String
    return [
      f("system.manufacturer", "Manufacturer", "Apple"),
      f("system.model", "Model", ui.model),
      f("system.device", "Model identifier", machineIdentifier(), note: "Hardware identifier string; DevFriend does not map it to a marketing name"),
      f("system.osName", "Operating system", ui.systemName),
      f("system.osVersion", "iOS version", ui.systemVersion),
      f("system.appVersion", "DevFriend version", version.map { "\($0) (\(build ?? "?"))" }, source: "application"),
      f("system.locale", "Locale", Locale.current.identifier),
      f("system.timeZone", "Time zone", TimeZone.current.identifier),
      f("system.uptime", "Time since boot", Int(ProcessInfo.processInfo.systemUptime * 1000), unit: "ms"),
    ]
  }

  private func memory() -> [[String: Any]] {
    var l: [[String: Any]] = [
      f("memory.total", "Total RAM", Int(clamping: ProcessInfo.processInfo.physicalMemory), unit: "bytes"),
    ]
    let avail = os_proc_available_memory()
    l.append(avail > 0
      ? f("memory.appAvailable", "Memory DevFriend may still use", Int(avail), unit: "bytes", source: "application",
          note: "Limit for this app before iOS may terminate it; not system free RAM")
      : unavailable("memory.appAvailable", "Memory DevFriend may still use", "Not reported", unit: "bytes"))
    l.append(unavailable("memory.available", "Available RAM", "iOS does not expose system-wide available memory to apps", unit: "bytes"))
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let kr = withUnsafeMutablePointer(to: &info) { ptr in
      ptr.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
        task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
      }
    }
    l.append(kr == KERN_SUCCESS
      ? f("memory.appPss", "DevFriend memory footprint", Int(clamping: info.phys_footprint), unit: "bytes", source: "application",
          note: "This app only")
      : unavailable("memory.appPss", "DevFriend memory footprint", "Not reported", unit: "bytes"))
    return l
  }

  private func storage() -> [[String: Any]] {
    let url = URL(fileURLWithPath: NSHomeDirectory())
    let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
    guard let v = try? url.resourceValues(forKeys: keys) else {
      return [unavailable("storage.total", "Internal storage (commonly called ROM): size", "iOS did not report storage", unit: "bytes")]
    }
    return [
      f("storage.total", "Internal storage (commonly called ROM): size", v.volumeTotalCapacity, unit: "bytes",
        note: "Size of the volume holding app data"),
      f("storage.available", "Internal storage: available", v.volumeAvailableCapacity, unit: "bytes",
        note: "Free space on the same volume"),
      f("storage.importantAvailable", "Available for important data", v.volumeAvailableCapacityForImportantUsage.map { Int($0) },
        unit: "bytes", note: "Includes space iOS can free by removing purgeable data"),
      f("storage.scope", "Measured filesystem", "Data volume of this app's container"),
    ]
  }

  private func battery(_ ui: UiValues) -> [[String: Any]] {
    var l: [[String: Any]] = []
    l.append(ui.batteryLevel >= 0
      ? f("battery.level", "Charge", Int((ui.batteryLevel * 100).rounded()), unit: "%", note: "iOS reports charge in 5% steps; not battery health")
      : unavailable("battery.level", "Charge", "Not reported (for example on the Simulator)", unit: "%"))
    let status: String?
    switch ui.batteryState {
    case .charging: status = "Charging"
    case .full: status = "Full"
    case .unplugged: status = "Discharging"
    default: status = nil
    }
    l.append(f("battery.status", "Status", status))
    if ui.batteryState != .unknown {
      l.append(f("battery.charging", "Charging", ui.batteryState == .charging || ui.batteryState == .full))
    } else {
      l.append(unavailable("battery.charging", "Charging", "Not reported"))
    }
    l.append(f("battery.powerSave", "Low Power Mode", ProcessInfo.processInfo.isLowPowerModeEnabled))
    l.append(unavailable("battery.health", "Health (OS category)", "iOS shows battery health only in Settings > Battery; apps cannot read it"))
    l.append(unavailable("battery.temperature", "Temperature", "iOS does not expose battery temperature to apps", unit: "°C"))
    l.append(unavailable("battery.cycleCount", "Charge cycles", "iOS does not expose cycle count to apps"))
    return l
  }

  private func cpu() -> [[String: Any]] {
    #if arch(arm64)
    let arch = "arm64"
    #elseif arch(x86_64)
    let arch = "x86_64"
    #else
    let arch = "unknown"
    #endif
    let thermal: String
    switch ProcessInfo.processInfo.thermalState {
    case .nominal: thermal = "Nominal"
    case .fair: thermal = "Fair"
    case .serious: thermal = "Serious"
    case .critical: thermal = "Critical"
    @unknown default: thermal = "Unknown"
    }
    return [
      f("cpu.abis", "Architecture", arch),
      f("cpu.cores", "CPU cores", ProcessInfo.processInfo.processorCount),
      f("cpu.activeCores", "Active CPU cores", ProcessInfo.processInfo.activeProcessorCount),
      f("cpu.hardware", "Hardware", machineIdentifier()),
      f("cpu.thermalStatus", "Thermal state", thermal, note: "ProcessInfo thermal state"),
      unavailable("cpu.systemUsage", "System CPU usage", "iOS does not let apps read system-wide CPU usage"),
    ]
  }

  private func network() -> [[String: Any]] {
    var l: [[String: Any]] = []
    if let p = lastPath {
      var t: [String] = []
      if p.usesInterfaceType(.wifi) { t.append("Wi-Fi") }
      if p.usesInterfaceType(.cellular) { t.append("Cellular") }
      if p.usesInterfaceType(.wiredEthernet) { t.append("Ethernet") }
      if p.usesInterfaceType(.other) { t.append("Other") }
      l.append(f("network.transport", "Transport", p.status == .satisfied ? (t.isEmpty ? "Other" : t.joined(separator: " + ")) : "None"))
      l.append(f("network.validated", "Usable network path", p.status == .satisfied,
                 note: "iOS reports whether a usable path exists; this is not an internet check"))
      l.append(f("network.metered", "Expensive (metered)", p.isExpensive))
      l.append(f("network.lowDataMode", "Low Data Mode", p.isConstrained))
    } else {
      l.append(unavailable("network.transport", "Transport", "Network status is not known yet; tap Refresh"))
    }
    let (v4, v6) = interfaceAddresses()
    l.append(f("network.ipv4", "Local IPv4", v4.isEmpty ? nil : v4.joined(separator: ", "), sensitive: true,
               note: v4.isEmpty ? "No IPv4 address on Wi-Fi or cellular" : nil))
    l.append(f("network.ipv6", "Local IPv6", v6.isEmpty ? nil : v6.joined(separator: ", "), sensitive: true,
               note: v6.isEmpty ? "No IPv6 address on Wi-Fi or cellular" : nil))
    l.append(unavailable("network.dns", "DNS servers", "iOS does not expose DNS servers to apps"))
    l.append(unavailable("network.gateway", "Default gateway", "iOS does not expose the gateway to apps"))
    l.append(restricted("network.ssid", "Wi-Fi network name (SSID)",
                        "iOS shows the Wi-Fi name only to apps with a special entitlement and location access; DevFriend does not request them."))
    l.append(unavailable("network.signal", "Signal strength", "iOS does not expose signal strength to apps", unit: "dBm"))
    return l
  }

  private func interfaceAddresses() -> ([String], [String]) {
    var v4: [String] = []
    var v6: [String] = []
    var ifaddr: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&ifaddr) == 0, let first = ifaddr else { return (v4, v6) }
    defer { freeifaddrs(ifaddr) }
    var ptr: UnsafeMutablePointer<ifaddrs>? = first
    while let p = ptr {
      let flags = Int32(p.pointee.ifa_flags)
      if let sa = p.pointee.ifa_addr, (flags & IFF_UP) != 0, (flags & IFF_LOOPBACK) == 0 {
        let name = String(cString: p.pointee.ifa_name)
        let family = sa.pointee.sa_family
        if (name.hasPrefix("en") || name.hasPrefix("pdp_ip")) && (family == UInt8(AF_INET) || family == UInt8(AF_INET6)) {
          var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
          let len = socklen_t(family == UInt8(AF_INET) ? MemoryLayout<sockaddr_in>.size : MemoryLayout<sockaddr_in6>.size)
          if getnameinfo(sa, len, &host, socklen_t(host.count), nil, 0, NI_NUMERICHOST) == 0 {
            let s = String(cString: host)
            let clean = s.components(separatedBy: "%").first ?? s
            if family == UInt8(AF_INET) {
              if !v4.contains(clean) { v4.append(clean) }
            } else if !v6.contains(clean) {
              v6.append(clean)
            }
          }
        }
      }
      ptr = p.pointee.ifa_next
    }
    return (v4, v6)
  }

  private func display(_ ui: UiValues) -> [[String: Any]] {
    return [
      f("display.widthPx", "Screen width (native, portrait)", ui.nativeWidth, unit: "px"),
      f("display.heightPx", "Screen height (native, portrait)", ui.nativeHeight, unit: "px"),
      f("display.density", "Scale factor", ui.scale, unit: "×"),
      f("display.nativeScale", "Native scale factor", ui.nativeScale, unit: "×"),
      f("display.logicalSize", "Logical size", "\(ui.pointsWidth) × \(ui.pointsHeight)", unit: "pt"),
      f("display.refreshRate", "Maximum refresh rate", ui.maxFps > 0 ? ui.maxFps : nil, unit: "Hz"),
      f("display.orientation", "Orientation", ui.orientation),
      f("display.textSize", "Text size (Dynamic Type)", ui.contentSize),
      f("display.darkMode", "Dark appearance", ui.dark),
    ]
  }

  private func identifiers() -> [[String: Any]] {
    return [
      restricted("identifiers.imei", "IMEI", "iOS does not give apps access to the IMEI."),
      restricted("identifiers.serial", "Serial number", "iOS does not give apps access to the serial number."),
      restricted("identifiers.mac", "Hardware MAC address", "iOS does not give apps access to the hardware MAC address."),
    ]
  }

  private func developer() -> [[String: Any]] {
    return [
      restricted("developer.enabled", "Developer Mode", "iOS does not expose the Developer Mode status to apps.", sensitive: false),
    ]
  }

  private func updates(_ ui: UiValues) -> [[String: Any]] {
    return [
      f("updates.osVersion", "iOS version", ui.systemVersion),
      unavailable("updates.note", "Update availability", "iOS does not tell apps whether an update is available. Open Settings > General > Software Update."),
    ]
  }

  // MARK: - apps / settings / sensors

  private func ownApp() -> [String: Any] {
    let info = Bundle.main.infoDictionary ?? [:]
    var m: [String: Any] = [
      "packageName": Bundle.main.bundleIdentifier ?? "devfriend",
      "label": (info["CFBundleDisplayName"] as? String) ?? (info["CFBundleName"] as? String) ?? "DevFriend",
      "isSystem": false,
      "permissions": [[String: Any]](),
    ]
    if let v = info["CFBundleShortVersionString"] as? String { m["versionName"] = v }
    if let b = info["CFBundleVersion"] as? String, let code = Int(b) { m["versionCode"] = code }
    return m
  }

  private func openSettings(_ target: String, result: @escaping FlutterResult) {
    // iOS only allows opening this app's own settings page.
    guard target == "appDetails", let url = URL(string: UIApplication.openSettingsURLString),
          UIApplication.shared.canOpenURL(url) else {
      result(false)
      return
    }
    UIApplication.shared.open(url, options: [:]) { ok in result(ok) }
  }

  private func sensors() -> [[String: Any]] {
    let motion = CMMotionManager()
    let device = UIDevice.current
    let wasProximity = device.isProximityMonitoringEnabled
    device.isProximityMonitoringEnabled = true
    let proximity = device.isProximityMonitoringEnabled
    device.isProximityMonitoringEnabled = wasProximity
    func s(_ type: String, _ available: Bool, _ name: String) -> [String: Any] {
      return ["type": type, "available": available, "name": name, "vendor": "Apple"]
    }
    return [
      s("accelerometer", motion.isAccelerometerAvailable, "Core Motion accelerometer"),
      s("gyroscope", motion.isGyroAvailable, "Core Motion gyroscope"),
      s("magnetometer", motion.isMagnetometerAvailable, "Core Motion magnetometer"),
      s("rotationVector", motion.isDeviceMotionAvailable, "Core Motion device motion"),
      s("pressure", CMAltimeter.isRelativeAltitudeAvailable(), "Barometric altimeter"),
      s("proximity", proximity, "Proximity sensor"),
      ["type": "light", "available": false],
    ]
  }
}

/// UIKit values that must be read on the main thread.
struct UiValues {
  var model = ""
  var systemName = ""
  var systemVersion = ""
  var batteryLevel: Float = -1
  var batteryState: UIDevice.BatteryState = .unknown
  var nativeWidth = 0
  var nativeHeight = 0
  var scale = 0.0
  var nativeScale = 0.0
  var pointsWidth = 0
  var pointsHeight = 0
  var maxFps = 0
  var orientation = "Portrait"
  var contentSize = ""
  var dark = false

  static func read() -> UiValues {
    var v = UiValues()
    let d = UIDevice.current
    v.model = d.model
    v.systemName = d.systemName
    v.systemVersion = d.systemVersion
    d.isBatteryMonitoringEnabled = true
    v.batteryLevel = d.batteryLevel
    v.batteryState = d.batteryState
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    if let screen = scene?.screen {
      v.nativeWidth = Int(screen.nativeBounds.width)
      v.nativeHeight = Int(screen.nativeBounds.height)
      v.scale = Double(screen.scale)
      v.nativeScale = Double(screen.nativeScale)
      v.pointsWidth = Int(screen.bounds.width)
      v.pointsHeight = Int(screen.bounds.height)
      v.maxFps = screen.maximumFramesPerSecond
      v.dark = screen.traitCollection.userInterfaceStyle == .dark
    }
    if let o = scene?.interfaceOrientation {
      v.orientation = o.isLandscape ? "Landscape" : "Portrait"
    }
    v.contentSize = UIApplication.shared.preferredContentSizeCategory.rawValue
    return v
  }
}

/// Channel `devfriend/auth_browser` (contract: lib/core/platform/auth_browser.dart).
/// `authorize({url, callbackScheme})` runs an `ASWebAuthenticationSession` (system browser sheet, shared
/// Safari cookies, never a web view the app can read) and answers with the redirect URL, or the error code
/// `cancelled` when the user closes the sheet. One sign-in at a time.
final class AuthBrowserBridge: NSObject, FlutterPlugin, ASWebAuthenticationPresentationContextProviding {
  private var session: ASWebAuthenticationSession?

  static func register(with registrar: FlutterPluginRegistrar) {
    let channel = FlutterMethodChannel(name: "devfriend/auth_browser", binaryMessenger: registrar.messenger())
    registrar.addMethodCallDelegate(AuthBrowserBridge(), channel: channel)
  }

  func handle(_ call: FlutterMethodCall, result: @escaping FlutterResult) {
    guard call.method == "authorize" else {
      result(FlutterMethodNotImplemented)
      return
    }
    guard let args = call.arguments as? [String: Any],
          let raw = args["url"] as? String, let url = URL(string: raw), url.scheme == "https",
          let scheme = args["callbackScheme"] as? String, !scheme.isEmpty else {
      result(FlutterError(code: "bad_args", message: "Invalid sign-in request", details: nil))
      return
    }
    if session != nil {
      result(FlutterError(code: "busy", message: "A sign-in is already open", details: nil))
      return
    }
    let s = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { [weak self] callback, error in
      DispatchQueue.main.async {
        self?.session = nil
        if let e = error as? ASWebAuthenticationSessionError, e.code == .canceledLogin {
          result(FlutterError(code: "cancelled", message: "Sign-in was cancelled", details: nil))
        } else if let e = error {
          result(FlutterError(code: "failed", message: e.localizedDescription, details: nil))
        } else {
          result(callback?.absoluteString)
        }
      }
    }
    s.presentationContextProvider = self
    s.prefersEphemeralWebBrowserSession = false
    session = s
    if !s.start() {
      session = nil
      result(FlutterError(code: "failed", message: "The sign-in window could not be opened", details: nil))
    }
  }

  func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
    let windows = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap { $0.windows }
    return windows.first { $0.isKeyWindow } ?? windows.first ?? ASPresentationAnchor()
  }
}
