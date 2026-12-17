import Foundation

/// Hamlib `rigctld` network protocol, using the documented "extended response" mode
/// (commands prefixed with `+\`). Each reply echoes the command name, lists `Key: value`
/// lines (or bare values), and ends with `RPRT <code>` where 0 means success.
///
/// Verified against `rigctld` 4.5.5, e.g.:
///   +\get_freq          → "get_freq:\nFrequency: 145000000\nRPRT 0\n"
///   +\get_level STRENGTH → "get_level: STRENGTH\n-44\nRPRT 0\n"
///   +\set_ptt 1          → "set_ptt: 1\nRPRT 0\n"
struct RigctlResponse: Equatable {
    var command: String
    var values: [String: String]
    var bareValues: [String]
    var code: Int

    var ok: Bool { code == 0 }

    func value(_ key: String) -> String? { values[key] ?? bareValues.first }

    /// Human-readable meaning of common Hamlib RIG_E* return codes.
    var errorDescription: String {
        switch code {
        case 0: return "OK"
        case -1: return "Invalid parameter"
        case -2: return "Invalid configuration"
        case -3: return "Out of memory"
        case -4: return "Function not implemented by this radio's Hamlib backend"
        case -5: return "Radio communication timed out"
        case -6: return "Radio I/O error"
        case -7: return "Internal Hamlib error"
        case -8: return "Protocol error"
        case -9: return "Command rejected by the radio"
        case -10: return "Argument truncated"
        case -11: return "Feature not available on this radio"
        case -12: return "Target VFO unaccessible"
        case -13: return "Communication bus error"
        case -16: return "Command not supported / invalid VFO"
        default: return "Hamlib error \(code)"
        }
    }
}

/// Incremental line parser for the rigctld stream.
struct RigctlStreamParser {
    private var buffer = ""
    private var lines: [String] = []

    /// Feed raw text; returns every complete response block received so far.
    mutating func feed(_ text: String) -> [RigctlResponse] {
        buffer += text
        var out: [RigctlResponse] = []
        while let nl = buffer.firstIndex(of: "\n") {
            let line = String(buffer[..<nl]).trimmingCharacters(in: .whitespacesAndNewlines)
            buffer.removeSubrange(...nl)
            if line.isEmpty { continue }
            if line.hasPrefix("RPRT") {
                let code = Int(line.dropFirst(4).trimmingCharacters(in: .whitespaces)) ?? -8
                out.append(Self.build(lines, code: code))
                lines.removeAll()
            } else {
                lines.append(line)
            }
        }
        return out
    }

    static func build(_ lines: [String], code: Int) -> RigctlResponse {
        var command = ""
        var values: [String: String] = [:]
        var bare: [String] = []
        for (i, line) in lines.enumerated() {
            if i == 0, let colon = line.firstIndex(of: ":") {
                // Echo line: "get_freq:" or "set_freq: 146940000"
                let name = String(line[..<colon])
                if !name.contains(" ") { command = name; continue }
            }
            // "Key: value" or "Key:<TAB>value" (dump_caps uses tabs).
            if let colon = line.firstIndex(of: ":") {
                let after = line.index(after: colon)
                if after == line.endIndex || line[after] == " " || line[after] == "\t" {
                    let key = String(line[..<colon])
                    values[key] = String(line[after...]).trimmingCharacters(in: .whitespaces)
                    continue
                }
            }
            bare.append(line)
        }
        return RigctlResponse(command: command, values: values, bareValues: bare, code: code)
    }
}

enum RigctlCommand {
    static func line(_ name: String, _ args: [String] = []) -> String {
        "+\\" + ([name] + args).joined(separator: " ") + "\n"
    }

    /// Hamlib STRENGTH is dB relative to S9 (S9 = 0 dB, 6 dB per S-unit).
    static func sMeter(fromDB db: Int) -> String {
        if db > 0 { return "S9+\(db)" }
        let s = max(0, min(9, 9 + Int((Double(db) / 6.0).rounded())))
        return "S\(s)"
    }

    /// Maps STRENGTH (≈ -54 … +60 dB) onto 0…1 for bar display.
    static func normalized(db: Int) -> Double {
        max(0, min(1, (Double(db) + 54) / 84))
    }
}
