import Core
import Foundation

/// What a printer has said about its spools, from its first full report and the partial ones after
/// it. A report names only what changed, so each is laid over what came before.
struct PrinterReport: Equatable {
    private struct Spool: Equatable {
        var material: String?
        var colour: String?
        var brand: String?
    }

    /// By Bambu's slot number, 1 to 4 in the first AMS. An empty slot has no spool.
    private var slots: [Int: Spool?] = [:]
    private var outside: Spool?
    /// Whether any report has said what is in the AMS.
    private(set) var hasSpools = false

    /// Lays a message from `device/<serial>/report` over what is known. Returns whether what the
    /// window shows changed. A message that is not JSON, or says nothing of spools, changes nothing.
    @discardableResult
    mutating func read(_ message: Data) -> Bool {
        guard let root = try? JSONSerialization.jsonObject(with: message) as? [String: Any], let print = root["print"] as? [String: Any] else { return false }
        let before = self
        if let ams = print["ams"] as? [String: Any], let units = ams["ams"] as? [[String: Any]] {
            for unit in units {
                // An AMS HT has an id from 128 and one slot, which Bambu does not number with the others.
                guard let unitID = Self.number(unit["id"]), unitID < 128 else { continue }
                for tray in unit["tray"] as? [[String: Any]] ?? [] {
                    guard let trayID = Self.number(tray["id"]), (0..<4).contains(trayID) else { continue }
                    let slot = unitID * 4 + trayID + 1
                    slots[slot] = Self.spool(tray, over: slots[slot] ?? nil)
                }
            }
            hasSpools = true
        }
        if let tray = print["vt_tray"] as? [String: Any] { outside = Self.spool(tray, over: outside) }
        return self != before
    }

    /// The slots in order, empty ones too, and the outside spool if one is on it.
    var filaments: [LoadedFilament] {
        var found = slots.keys.sorted().map { slot in
            let spool = slots[slot] ?? nil
            return LoadedFilament(.slot(slot), material: spool?.material, colour: spool?.colour, name: spool?.brand)
        }
        if let outside { found.append(LoadedFilament(.outside, material: outside.material, colour: outside.colour, name: outside.brand)) }
        return found
    }

    /// A tray of a report. One that says only its id and state is empty; an empty type is too.
    /// Otherwise what it leaves out is as it was.
    private static func spool(_ tray: [String: Any], over earlier: Spool?) -> Spool? {
        if let type = tray["tray_type"] as? String, type.isEmpty { return nil }
        guard tray["tray_type"] != nil || !Set(tray.keys).isSubset(of: ["id", "state"]) else { return nil }
        var spool = earlier ?? Spool()
        if let type = tray["tray_type"] as? String { spool.material = type }
        if let colour = tray["tray_color"] as? String { spool.colour = Self.hex(colour) }
        if let brand = tray["tray_sub_brands"] as? String { spool.brand = brand.isEmpty ? nil : brand }
        return spool.material == nil ? nil : spool
    }

    /// "#E8D44D" for "E8D44DFF", which ends in its opacity.
    static func hex(_ reported: String) -> String? {
        let digits = reported.prefix(6).uppercased()
        guard digits.count == 6, digits.allSatisfy(\.isHexDigit) else { return nil }
        return "#" + digits
    }

    /// Bambu writes its ids as text, "0", and sometimes as numbers.
    private static func number(_ value: Any?) -> Int? {
        (value as? String).flatMap { Int($0) } ?? (value as? Int)
    }
}
