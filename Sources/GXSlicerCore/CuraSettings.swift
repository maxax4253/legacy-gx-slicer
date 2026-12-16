import Foundation

/// One setting from Cura's fdmprinter / fdmextruder definitions.
public struct SettingDefinition: Sendable {
    public let key: String
    public let type: String
    public let defaultValue: PyValue
    public let formula: PyExpression?
    /// Whether CuraEngine accepts it for one model on its own.
    public var perMesh = true
}

/// The settings tree from CuraEngine's definition files, flattened by key.
public struct CuraDefinitions: Sendable {
    public let settings: [String: SettingDefinition]
    public let printerFile: URL
    public let extruderFile: URL

    /// `folder` holds fdmprinter.def.json and fdmextruder.def.json.
    public init(folder: URL) throws {
        printerFile = folder.appendingPathComponent("fdmprinter.def.json")
        extruderFile = folder.appendingPathComponent("fdmextruder.def.json")
        var all = [String: SettingDefinition]()
        for file in [printerFile, extruderFile] {
            let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any]
            guard let tree = json?["settings"] as? [String: Any] else {
                throw PyError("\(file.lastPathComponent) has no settings")
            }
            try Self.flatten(tree, into: &all)
        }
        settings = all
    }

    private static func flatten(_ tree: [String: Any], into out: inout [String: SettingDefinition]) throws {
        for (key, raw) in tree {
            guard let node = raw as? [String: Any] else { continue }
            if let type = node["type"] as? String, type != "category" {
                let formula = try (node["value"] as? String).map { try PyExpression($0) }
                // A literal "value" (not a formula) acts as the default.
                var def = pyValue(node["default_value"])
                if node["value"] != nil, !(node["value"] is String) { def = pyValue(node["value"]) }
                out[key] = SettingDefinition(key: key, type: type, defaultValue: def, formula: formula,
                                             perMesh: node["settable_per_mesh"] as? Bool ?? true)
            }
            if let children = node["children"] as? [String: Any] {
                try flatten(children, into: &out)
            }
        }
    }

    static func pyValue(_ any: Any?) -> PyValue {
        switch any {
        case let n as NSNumber:
            // JSONSerialization gives NSNumber for bools too.
            if CFGetTypeID(n) == CFBooleanGetTypeID() { return .bool(n.boolValue) }
            return .number(n.doubleValue)
        case let s as String: return .string(s)
        case let l as [Any]: return .list(l.map { pyValue($0) })
        default: return .none
        }
    }
}

/// A value set by a profile: either a literal or a Cura-style formula.
public enum SettingOverride: Sendable, ExpressibleByFloatLiteral, ExpressibleByIntegerLiteral,
    ExpressibleByBooleanLiteral, ExpressibleByStringLiteral {
    case value(PyValue)
    case formula(String)

    public init(floatLiteral v: Double) { self = .value(.number(v)) }
    public init(integerLiteral v: Int) { self = .value(.number(Double(v))) }
    public init(booleanLiteral v: Bool) { self = .value(.bool(v)) }
    /// A string starting with "=" is a formula, as in Cura's profile files.
    public init(stringLiteral s: String) {
        self = s.hasPrefix("=") ? .formula(String(s.dropFirst())) : .value(.string(s))
    }
}

/// Works out every setting's value the way Cura's front end does before it calls the engine.
public struct SettingsResolver {
    public let definitions: CuraDefinitions
    public var overrides: [String: SettingOverride]

    public init(definitions: CuraDefinitions, overrides: [String: SettingOverride]) {
        self.definitions = definitions
        self.overrides = overrides
    }

    /// Every setting, typed like Cura types them.
    public func resolveAll() throws -> [String: PyValue] {
        var memo = [String: PyValue]()
        var visiting = Set<String>()
        var compiled = [String: PyExpression]()
        for (k, o) in overrides {
            if case .formula(let f) = o { compiled[k] = try PyExpression(f) }
            guard definitions.settings[k] != nil else { throw PyError("unknown setting \(k)") }
        }

        func value(_ key: String) throws -> PyValue {
            if let v = memo[key] { return v }
            guard let def = definitions.settings[key] else { throw PyError("unknown setting \(key)") }
            guard !visiting.contains(key) else { throw PyError("settings loop at \(key)") }
            visiting.insert(key)
            defer { visiting.remove(key) }
            var raw: PyValue
            if let o = overrides[key] {
                switch o {
                case .value(let v): raw = v
                case .formula: raw = try compiled[key]!.evaluate(value)
                }
            } else if let f = def.formula {
                do {
                    raw = try f.evaluate(value)
                } catch let e as PyError {
                    throw PyError("\(key): \(e.description)")
                }
            } else {
                raw = def.defaultValue
            }
            let typed = Self.coerce(raw, to: def.type)
            memo[key] = typed
            return typed
        }

        for key in definitions.settings.keys { _ = try value(key) }
        return memo
    }

    /// Cura converts results to the setting's declared type.
    static func coerce(_ v: PyValue, to type: String) -> PyValue {
        switch type {
        case "float":
            return v.asNumber.map { .number($0) } ?? v
        case "int", "extruder", "optional_extruder":
            guard let d = v.asNumber else { return v }
            return .number(d.rounded(.towardZero))
        case "bool":
            if case .string(let s) = v { return .bool(s == "True" || s == "true") }
            return .bool(v.truthy)
        default:
            return v
        }
    }

    /// The text CuraEngine expects on its command line for a value.
    public static func engineString(_ v: PyValue) -> String {
        switch v {
        case .list(let l): return "[" + l.map { engineString($0) }.joined(separator: ",") + "]"
        default: return v.description
        }
    }
}
