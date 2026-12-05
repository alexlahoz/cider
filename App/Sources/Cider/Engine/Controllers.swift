import Foundation
import GameController
import Observation

/// Game controllers connected to the Mac, and which ones Windows programs see.
@Observable
@MainActor
final class Controllers {
    static let shared = Controllers()

    struct Pad: Identifiable, Equatable {
        let id: ObjectIdentifier
        /// "DualSense Wireless Controller", "Xbox Wireless Controller"…
        let name: String
        let kind: Kind
        /// 0…1, when the controller reports it.
        let battery: Float?
        let charging: Bool

        enum Kind { case xbox, playstation, nintendo, other }

        var symbol: String {
            switch kind {
            case .xbox: return "xbox.logo"
            case .playstation: return "playstation.logo"
            default: return "gamecontroller.fill"
            }
        }
    }

    /// Result of running the Windows-side test.
    struct WindowsView: Equatable {
        /// XInput slots in use (Xbox-style controllers, what most games read).
        var xinput: [Int]
        /// DirectInput controller names (older games).
        var dinput: [String]
        var seesController: Bool { !xinput.isEmpty || !dinput.isEmpty }
    }

    private(set) var pads: [Pad] = []
    var windowsView: WindowsView?
    var testing = false

    private init() {
        let nc = NotificationCenter.default
        for name in [Notification.Name.GCControllerDidConnect, .GCControllerDidDisconnect] {
            nc.addObserver(forName: name, object: nil, queue: .main) { _ in
                MainActor.assumeIsolated {
                    Controllers.shared.refresh()
                    Controllers.shared.windowsView = nil
                }
            }
        }
        refresh()
    }

    func refresh() {
        pads = GCController.controllers().map { c in
            let category = c.productCategory.lowercased()
            let kind: Pad.Kind
            if category.contains("xbox") { kind = .xbox }
            else if category.contains("dualsense") || category.contains("dualshock") || category.contains("playstation") { kind = .playstation }
            else if category.contains("switch") || category.contains("joy-con") || category.contains("nintendo") { kind = .nintendo }
            else { kind = .other }
            let battery = c.battery.map { $0.batteryState == .unknown ? nil : $0.batteryLevel } ?? nil
            // Third-party pads often report just "Controller": name them by type instead.
            let vendor = c.vendorName?.trimmingCharacters(in: .whitespaces) ?? ""
            let generic = vendor.isEmpty || ["controller", "gamepad", "game controller"].contains(vendor.lowercased())
            let name: String
            if !generic { name = vendor }
            else {
                switch kind {
                case .xbox: name = String(localized: "Xbox controller")
                case .playstation: name = String(localized: "PlayStation controller")
                case .nintendo: name = String(localized: "Nintendo controller")
                case .other: name = c.productCategory.isEmpty || c.productCategory.lowercased() == "controller"
                    ? String(localized: "Game controller") : c.productCategory
                }
            }
            return Pad(id: ObjectIdentifier(c), name: name, kind: kind,
                       battery: battery, charging: c.battery?.batteryState == .charging)
        }
    }

    /// Runs cider-padtest.exe in Cider's Windows to see which controllers Windows programs get.
    func testInWindows(wine: WineEnvironment) {
        guard !testing else { return }
        testing = true
        let tool = wine.paths.runtime.appendingPathComponent("cider-padtest.exe")
        Task {
            let out = await wine.capture([tool.path], timeout: 60)
            var view = WindowsView(xinput: [], dinput: [])
            for line in out.split(whereSeparator: \.isNewline).map({ $0.trimmingCharacters(in: .whitespaces) }) {
                if line.hasPrefix("xinput "), let slot = Int(line.dropFirst(7)) { view.xinput.append(slot) }
                if line.hasPrefix("dinput ") { view.dinput.append(String(line.dropFirst(7))) }
            }
            windowsView = out.contains("done") ? view : nil
            testing = false
        }
    }
}
