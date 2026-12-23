import Foundation

/// Short things said while a task is running or a question is up.
public enum Spoken: Equatable, Sendable {
    case yes, always, no, stop, resume, autoOn, autoOff

    /// Only the whole phrase counts, so "yes but change the title" is not a yes.
    public static func parse(_ s: String) -> Spoken? {
        let t = s.lowercased().replacingOccurrences(of: "’", with: "'")
            .components(separatedBy: CharacterSet.letters.union(CharacterSet(charactersIn: "' ")).inverted).joined()
            .split(separator: " ").joined(separator: " ")
        switch t {
        case "yes", "yeah", "yep", "yes please", "do it", "yes do it", "go for it": return .yes
        case "always", "yes always", "always allow", "always yes", "yes to all", "accept all", "allow all": return .always
        case "no", "nope", "no thanks", "don't", "no don't", "don't do it": return .no
        case "stop", "stop it", "cancel", "never mind", "nevermind", "stop stop": return .stop
        case "continue", "go on", "keep going", "carry on", "resume": return .resume
        case "auto mode", "auto mode on", "turn on auto mode", "turn auto mode on", "auto accept", "auto accept on": return .autoOn
        case "auto mode off", "turn off auto mode", "turn auto mode off", "auto accept off", "stop auto mode": return .autoOff
        default: return nil
        }
    }
}
