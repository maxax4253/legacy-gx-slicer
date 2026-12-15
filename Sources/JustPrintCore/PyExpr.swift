import Foundation

/// A tiny evaluator for the Python expressions in Cura's setting definitions
/// (fdmprinter.def.json). It covers exactly what those files use: numbers, strings,
/// booleans, lists, arithmetic, comparisons, `and`/`or`/`not`, `x if c else y`,
/// `in`, attribute calls like `math.sqrt`, and a fixed set of functions.
/// It is checked against real Python in the tests.
public indirect enum PyValue: Equatable, CustomStringConvertible, Sendable {
    case number(Double)
    case bool(Bool)
    case string(String)
    case list([PyValue])
    case none

    public var truthy: Bool {
        switch self {
        case .number(let d): d != 0
        case .bool(let b): b
        case .string(let s): !s.isEmpty
        case .list(let l): !l.isEmpty
        case .none: false
        }
    }

    /// Python treats True/False as 1/0 in arithmetic.
    public var asNumber: Double? {
        switch self {
        case .number(let d): d
        case .bool(let b): b ? 1 : 0
        case .string(let s): Double(s.trimmingCharacters(in: .whitespaces))
        default: nil
        }
    }

    public var description: String {
        switch self {
        case .number(let d): PyValue.format(d)
        case .bool(let b): b ? "True" : "False"
        case .string(let s): s
        case .list(let l): "[" + l.map(\.description).joined(separator: ", ") + "]"
        case .none: "None"
        }
    }

    static func format(_ d: Double) -> String {
        if d.isFinite, d == d.rounded(), abs(d) < 1e15 { return String(Int64(d)) }
        return String(d)
    }
}

public struct PyError: Error, CustomStringConvertible {
    public let description: String
    init(_ s: String) { description = s }
}

// MARK: - Syntax tree

indirect enum PyNode {
    case literal(PyValue)
    case name(String)
    case list([PyNode])
    case unary(String, PyNode)
    case binary(String, PyNode, PyNode)
    case compare(PyNode, [(String, PyNode)])
    case and(PyNode, PyNode)
    case or(PyNode, PyNode)
    case ifElse(then: PyNode, cond: PyNode, else: PyNode)
    case call(String, [PyNode])
    case subscriptIndex(PyNode, PyNode)
}

// MARK: - Tokenizer

private enum Token: Equatable {
    case number(Double), string(String), name(String), op(String), end
}

private func tokenize(_ s: String) throws -> [Token] {
    var out = [Token]()
    let c = Array(s)
    var i = 0
    while i < c.count {
        let ch = c[i]
        if ch.isWhitespace { i += 1; continue }
        if ch.isNumber || (ch == "." && i + 1 < c.count && c[i + 1].isNumber) {
            var j = i
            while j < c.count, c[j].isNumber || c[j] == "." { j += 1 }
            if j < c.count, c[j] == "e" || c[j] == "E" {
                var k = j + 1
                if k < c.count, c[k] == "+" || c[k] == "-" { k += 1 }
                if k < c.count, c[k].isNumber {
                    j = k
                    while j < c.count, c[j].isNumber { j += 1 }
                }
            }
            guard let d = Double(String(c[i..<j])) else { throw PyError("bad number in \(s)") }
            out.append(.number(d))
            i = j
            continue
        }
        if ch.isLetter || ch == "_" {
            var j = i
            while j < c.count, c[j].isLetter || c[j].isNumber || c[j] == "_" || c[j] == "." { j += 1 }
            out.append(.name(String(c[i..<j])))
            i = j
            continue
        }
        if ch == "'" || ch == "\"" {
            var j = i + 1
            var str = ""
            while j < c.count, c[j] != ch {
                if c[j] == "\\", j + 1 < c.count { j += 1 }
                str.append(c[j])
                j += 1
            }
            guard j < c.count else { throw PyError("unterminated string in \(s)") }
            out.append(.string(str))
            i = j + 1
            continue
        }
        let two = i + 1 < c.count ? String(c[i...i + 1]) : ""
        if ["**", "//", "==", "!=", "<=", ">="].contains(two) {
            out.append(.op(two))
            i += 2
            continue
        }
        if "+-*/%<>()[],".contains(ch) {
            out.append(.op(String(ch)))
            i += 1
            continue
        }
        throw PyError("unexpected '\(ch)' in \(s)")
    }
    out.append(.end)
    return out
}

// MARK: - Parser (Python precedence: if-else < or < and < not < compare < +,- < *,/,//,% < unary < ** < call)

private struct Parser {
    var t: [Token]
    var p = 0
    let source: String

    var peek: Token { t[p] }
    mutating func next() -> Token { defer { p += 1 }; return t[p] }
    func isName(_ n: String) -> Bool { peek == .name(n) }
    mutating func expect(_ o: String) throws {
        guard next() == .op(o) else { throw PyError("expected \(o) in \(source)") }
    }

    mutating func expression() throws -> PyNode {
        let body = try orExpr()
        if isName("if") {
            p += 1
            let cond = try orExpr()
            guard isName("else") else { throw PyError("missing else in \(source)") }
            p += 1
            let other = try expression()
            return .ifElse(then: body, cond: cond, else: other)
        }
        return body
    }

    mutating func orExpr() throws -> PyNode {
        var l = try andExpr()
        while isName("or") { p += 1; l = .or(l, try andExpr()) }
        return l
    }

    mutating func andExpr() throws -> PyNode {
        var l = try notExpr()
        while isName("and") { p += 1; l = .and(l, try notExpr()) }
        return l
    }

    mutating func notExpr() throws -> PyNode {
        if isName("not") { p += 1; return .unary("not", try notExpr()) }
        return try comparison()
    }

    mutating func comparison() throws -> PyNode {
        let first = try additive()
        var ops = [(String, PyNode)]()
        while true {
            if case .op(let o) = peek, ["==", "!=", "<", ">", "<=", ">="].contains(o) {
                p += 1
                ops.append((o, try additive()))
            } else if isName("in") {
                p += 1
                ops.append(("in", try additive()))
            } else if isName("not"), t[p + 1] == .name("in") {
                p += 2
                ops.append(("not in", try additive()))
            } else {
                break
            }
        }
        return ops.isEmpty ? first : .compare(first, ops)
    }

    mutating func additive() throws -> PyNode {
        var l = try multiplicative()
        while case .op(let o) = peek, o == "+" || o == "-" {
            p += 1
            l = .binary(o, l, try multiplicative())
        }
        return l
    }

    mutating func multiplicative() throws -> PyNode {
        var l = try unary()
        while case .op(let o) = peek, ["*", "/", "//", "%"].contains(o) {
            p += 1
            l = .binary(o, l, try unary())
        }
        return l
    }

    mutating func unary() throws -> PyNode {
        if case .op(let o) = peek, o == "-" || o == "+" {
            p += 1
            return .unary(o, try unary())
        }
        return try power()
    }

    mutating func power() throws -> PyNode {
        let base = try postfix()
        if peek == .op("**") {
            p += 1
            return .binary("**", base, try unary())   // right-associative, binds tighter than unary on the left
        }
        return base
    }

    mutating func postfix() throws -> PyNode {
        var n = try atom()
        while peek == .op("[") {
            p += 1
            let i = try expression()
            try expect("]")
            n = .subscriptIndex(n, i)
        }
        return n
    }

    mutating func atom() throws -> PyNode {
        switch next() {
        case .number(let d): return .literal(.number(d))
        case .string(let s): return .literal(.string(s))
        case .name(let n):
            switch n {
            case "True": return .literal(.bool(true))
            case "False": return .literal(.bool(false))
            case "None": return .literal(.none)
            default: break
            }
            if peek == .op("(") {
                p += 1
                var args = [PyNode]()
                if peek != .op(")") {
                    args.append(try expression())
                    while peek == .op(",") { p += 1; args.append(try expression()) }
                }
                try expect(")")
                return .call(n, args)
            }
            return .name(n)
        case .op("("):
            let e = try expression()
            try expect(")")
            return e
        case .op("["):
            var items = [PyNode]()
            if peek != .op("]") {
                items.append(try expression())
                while peek == .op(",") {
                    p += 1
                    if peek == .op("]") { break }
                    items.append(try expression())
                }
            }
            try expect("]")
            return .list(items)
        default:
            throw PyError("can't parse \(source)")
        }
    }
}

public struct PyExpression: @unchecked Sendable {
    let root: PyNode
    public let source: String

    public init(_ source: String) throws {
        var parser = Parser(t: try tokenize(source), source: source)
        root = try parser.expression()
        guard parser.peek == .end else { throw PyError("unexpected text after expression: \(source)") }
        self.source = source
    }

    /// Evaluates with `lookup` supplying setting values by name.
    public func evaluate(_ lookup: (String) throws -> PyValue) throws -> PyValue {
        try eval(root, lookup)
    }
}

// MARK: - Evaluator

private func eval(_ n: PyNode, _ lookup: (String) throws -> PyValue) throws -> PyValue {
    func num(_ v: PyValue) throws -> Double {
        guard let d = v.asNumber else { throw PyError("expected a number, got \(v)") }
        return d
    }
    switch n {
    case .literal(let v):
        return v
    case .name(let name):
        if name == "math.pi" { return .number(.pi) }
        return try lookup(name)
    case .list(let items):
        return .list(try items.map { try eval($0, lookup) })
    case .unary(let o, let x):
        let v = try eval(x, lookup)
        switch o {
        case "not": return .bool(!v.truthy)
        case "-": return .number(-(try num(v)))
        default: return .number(try num(v))
        }
    case .binary(let o, let a, let b):
        let l = try eval(a, lookup), r = try eval(b, lookup)
        if o == "+", case .string(let x) = l, case .string(let y) = r { return .string(x + y) }
        if o == "+", case .list(let x) = l, case .list(let y) = r { return .list(x + y) }
        let x = try num(l), y = try num(r)
        switch o {
        case "+": return .number(x + y)
        case "-": return .number(x - y)
        case "*": return .number(x * y)
        case "/":
            guard y != 0 else { throw PyError("division by zero") }
            return .number(x / y)
        case "//":
            guard y != 0 else { throw PyError("division by zero") }
            return .number((x / y).rounded(.down))
        case "%":
            guard y != 0 else { throw PyError("modulo by zero") }
            let m = x.truncatingRemainder(dividingBy: y)
            return .number(m != 0 && (m < 0) != (y < 0) ? m + y : m)   // Python sign rule
        case "**": return .number(pow(x, y))
        default: throw PyError("unknown operator \(o)")
        }
    case .compare(let first, let ops):
        var left = try eval(first, lookup)
        for (o, rn) in ops {
            let right = try eval(rn, lookup)
            guard try compare(o, left, right) else { return .bool(false) }
            left = right
        }
        return .bool(true)
    case .and(let a, let b):
        let l = try eval(a, lookup)
        return l.truthy ? try eval(b, lookup) : l
    case .or(let a, let b):
        let l = try eval(a, lookup)
        return l.truthy ? l : try eval(b, lookup)
    case .ifElse(let then, let cond, let other):
        return try eval(cond, lookup).truthy ? try eval(then, lookup) : try eval(other, lookup)
    case .subscriptIndex(let base, let index):
        guard case .list(let l) = try eval(base, lookup) else { throw PyError("can only index lists") }
        var i = Int(try num(try eval(index, lookup)))
        if i < 0 { i += l.count }
        guard l.indices.contains(i) else { throw PyError("index out of range") }
        return l[i]
    case .call(let f, let argNodes):
        // map(abs, ...) passes a function name, not a value.
        if f == "map", argNodes.count == 2, case .name(let fn) = argNodes[0] {
            guard case .list(let l) = try eval(argNodes[1], lookup) else { throw PyError("map needs a list") }
            return .list(try l.map { try callBuiltin(fn, [$0]) })
        }
        let args = try argNodes.map { try eval($0, lookup) }
        return try callBuiltin(f, args, lookup: lookup)
    }
}

private func compare(_ o: String, _ l: PyValue, _ r: PyValue) throws -> Bool {
    switch o {
    case "in", "not in":
        let found: Bool
        switch r {
        case .list(let items): found = items.contains { equal($0, l) }
        case .string(let s):
            guard case .string(let sub) = l else { throw PyError("'in <string>' needs a string") }
            found = s.contains(sub)
        default: throw PyError("'in' needs a list or string")
        }
        return o == "in" ? found : !found
    case "==": return equal(l, r)
    case "!=": return !equal(l, r)
    default:
        if case .string(let a) = l, case .string(let b) = r {
            switch o {
            case "<": return a < b
            case ">": return a > b
            case "<=": return a <= b
            default: return a >= b
            }
        }
        guard let a = l.asNumber, let b = r.asNumber else { throw PyError("can't compare \(l) and \(r)") }
        switch o {
        case "<": return a < b
        case ">": return a > b
        case "<=": return a <= b
        default: return a >= b
        }
    }
}

private func equal(_ a: PyValue, _ b: PyValue) -> Bool {
    switch (a, b) {
    case (.string(let x), .string(let y)): return x == y
    case (.list(let x), .list(let y)): return x.count == y.count && zip(x, y).allSatisfy { equal($0, $1) }
    case (.none, .none): return true
    case (.none, _), (_, .none): return false
    case (.string, _), (_, .string): return false
    default: return a.asNumber == b.asNumber
    }
}

/// Python's round(): halves go to the even neighbour.
func pyRound(_ x: Double, _ digits: Int = 0) -> Double {
    let m = pow(10, Double(digits))
    return (x * m).rounded(.toNearestOrEven) / m
}

private func callBuiltin(_ f: String, _ a: [PyValue], lookup: (String) throws -> PyValue = { throw PyError("no setting \($0) here") }) throws -> PyValue {
    func num(_ i: Int) throws -> Double {
        guard a.indices.contains(i), let d = a[i].asNumber else { throw PyError("\(f) needs a number") }
        return d
    }
    /// max(a, b, ...) or max([a, b, ...])
    func items() -> [PyValue] {
        if a.count == 1, case .list(let l) = a[0] { return l }
        return a
    }
    switch f {
    case "math.sqrt": return .number(sqrt(try num(0)))
    case "math.log": return a.count > 1 ? .number(log(try num(0)) / log(try num(1))) : .number(log(try num(0)))
    case "math.ceil": return .number(ceil(try num(0)))
    case "math.floor": return .number(floor(try num(0)))
    case "math.tan": return .number(tan(try num(0)))
    case "math.radians": return .number(try num(0) * .pi / 180)
    case "abs": return .number(abs(try num(0)))
    case "int":
        if case .string(let s) = a.first, let d = Double(s) { return .number(d.rounded(.towardZero)) }
        return .number(try num(0).rounded(.towardZero))
    case "float": return .number(try num(0))
    case "round": return .number(pyRound(try num(0), a.count > 1 ? Int(try num(1)) : 0))
    case "max", "min":
        let nums = try items().map { v -> Double in
            guard let d = v.asNumber else { throw PyError("\(f) needs numbers") }
            return d
        }
        guard let first = nums.first else { throw PyError("\(f) of empty list") }
        return .number(nums.dropFirst().reduce(first, f == "max" ? Swift.max : Swift.min))
    case "sum": return .number(try items().reduce(0) { try $0 + ($1.asNumber ?? { throw PyError("sum needs numbers") }()) })
    case "len": return .number(Double(items().count))
    case "any": return .bool(items().contains(where: \.truthy))
    case "all": return .bool(items().allSatisfy(\.truthy))
    // Cura's helpers, for a single-extruder printer.
    case "resolveOrValue":
        guard case .string(let key) = a.first else { throw PyError("resolveOrValue needs a name") }
        return try lookup(key)
    case "extruderValue":
        guard a.count == 2, case .string(let key) = a[1] else { throw PyError("extruderValue needs a name") }
        return try lookup(key)
    case "extruderValues":
        guard case .string(let key) = a.first else { throw PyError("extruderValues needs a name") }
        return .list([try lookup(key)])
    case "defaultExtruderPosition", "anyExtruderWithMaterial":
        return .string("0")
    default:
        throw PyError("unknown function \(f)")
    }
}
