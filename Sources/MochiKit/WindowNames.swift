import Foundation

/// What Mochi read in the call app's window at one moment: the names on the tiles and the one that
/// looked like the active speaker. Kept in the call's folder (window-names.json) on this Mac only:
/// names and times, never a picture.
public struct WindowSighting: Codable, Hashable, Sendable {
    /// Seconds on the call's timeline (the mic track), like transcript times.
    public var time: Double
    public var names: [String]
    /// The name on the highlighted tile. Nil when it was not clear.
    public var active: String?
    /// Only his side was talking then: a name lit up at such moments is his own tile.
    public var meOnly: Bool?

    public init(time: Double, names: [String], active: String?, meOnly: Bool? = nil) {
        self.time = time
        self.names = names
        self.active = active
        self.meOnly = meOnly
    }
}

/// Names from the call window: cleaning what text recognition read, and turning many small
/// sightings into a suggested name per voice ("Lena?"), never a confirmed one.
public enum WindowNames {
    /// Words on call screens that are not names.
    static let interface: Set<String> = [
        "you", "mute", "unmute", "muted", "present", "presenting", "presentation", "leave", "chat", "people",
        "participants", "participant", "recording", "raise", "hand", "reactions", "react", "share", "screen", "more",
        "meeting", "details", "join", "joined", "camera", "mic", "microphone", "speaker", "settings", "gallery",
        "view", "others", "other", "host", "co-host", "cohost", "copy", "link", "turn", "on", "off", "captions",
        "activities", "apps", "rooms", "room", "end", "call", "zoom", "teams", "google", "meet", "microsoft",
        "waiting", "admit", "everyone", "pin", "pinned", "spotlight", "hide", "show", "video", "audio", "stop",
        "start", "security", "summary", "whiteboard", "notes", "calendar", "activity", "files", "search", "guest",
        "external", "organizer", "is", "the", "and", "with", "your", "are", "to", "of", "in", "at", "for",
        "connecting", "reconnecting", "unstable", "connection", "network", "live", "now", "new", "add",
    ]

    /// A person's name as shown on a tile ("Lena Fischer", "Marco Ruiz (Host)"), or nil for
    /// anything that is not one (buttons, times, e-mail addresses, read errors).
    public static func clean(_ raw: String) -> String? {
        var text = raw
        // "(Host)", "(You)", "(Guest)" and the like.
        while let open = text.firstIndex(of: "("), let close = text[open...].firstIndex(of: ")") {
            text.removeSubrange(open...close)
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard text.count >= 2, text.count <= 40,
              !text.contains(where: { $0.isNumber || "@:/|#_=+*<>[]{}".contains($0) }) else { return nil }
        let words = text.split(separator: " ").map(String.init)
        guard (1...4).contains(words.count) else { return nil }
        for w in words {
            guard let first = w.first, first.isLetter, first.isUppercase,
                  w.allSatisfy({ $0.isLetter || "'-.".contains($0) }) else { return nil }
        }
        if words.allSatisfy({ interface.contains($0.lowercased()) }) { return nil }
        return words.joined(separator: " ")
    }

    static func key(_ s: String) -> String {
        s.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
    }

    static func firstWord(_ s: String) -> String { String(s.split(separator: " ").first ?? "") }

    /// Whether a name is the owner's own (his tile, or a name he goes by).
    public static func isOwn(_ name: String, own: Set<String>) -> Bool {
        let n = key(name), f = key(firstWord(name))
        return own.contains { o in
            let k = key(o)
            return !k.isEmpty && (k == n || (k.split(separator: " ").count == 1 && k == f) || key(firstWord(o)) == n)
        }
    }

    /// The invitee's own spelling for a name read from the window (first names compared, without
    /// accents or case), else the name as read.
    public static func spelled(_ name: String, invitees: [String]) -> String {
        let n = key(name), f = key(firstWord(name))
        if let full = invitees.first(where: { key($0) == n }) { return full }
        if let match = invitees.first(where: { key(firstWord($0)) == f }) { return match }
        return name
    }

    /// For each voice of the other side (speaker IDs on `segments`), the name that was the active
    /// speaker while that voice talked, when the evidence is clear: at least `minVotes` sightings,
    /// 60 percent of that voice's sightings, and twice the next name. Never his own name, and one
    /// name for one voice only (the voice with more votes keeps it).
    public static func suggestions(_ sightings: [WindowSighting], segments: [Segment], own: Set<String>,
                                   invitees: [String] = [], minVotes: Int = 3) -> [String: String] {
        // Names he already gave a voice of this call are not suggested for another.
        let confirmed = Set(segments.compactMap(\.name).map(key))
        var votes: [String: [String: Int]] = [:]
        let them = segments.filter { $0.speaker == .them && $0.speakerID != nil }
        // His display name in the call may not be one Mochi knows: a name lit up mostly while only
        // he talked is his.
        let lit = Dictionary(grouping: sightings.filter { $0.active != nil }, by: { key($0.active!) })
        let his = Set(lit.filter { _, s in
            let mine = s.filter { $0.meOnly == true }.count
            return mine >= 2 && Double(mine) >= 0.5 * Double(s.count)
        }.keys)
        for s in sightings where s.meOnly != true {
            guard let active = s.active, !isOwn(active, own: own), !his.contains(key(active)) else { continue }
            // The voice talking at that moment, when exactly one is.
            let talking = Set(them.filter { $0.start - 0.5 <= s.time && s.time <= $0.end + 0.5 }.compactMap(\.speakerID))
            guard talking.count == 1, let id = talking.first else { continue }
            votes[id, default: [:]][key(active), default: 0] += 1
        }
        var spelling: [String: String] = [:]
        for s in sightings { if let a = s.active { spelling[key(a)] = spelling[key(a)] ?? a } }
        var winners: [(id: String, name: String, votes: Int)] = []
        for (id, counts) in votes {
            let ranked = counts.sorted { $0.value > $1.value }
            guard let best = ranked.first else { continue }
            let total = counts.values.reduce(0, +)
            let second = ranked.dropFirst().first?.value ?? 0
            guard best.value >= minVotes, Double(best.value) >= 0.6 * Double(total), best.value >= 2 * second else { continue }
            winners.append((id, best.key, best.value))
        }
        var out: [String: String] = [:]
        var taken: Set<String> = []
        for w in winners.sorted(by: { $0.votes > $1.votes }) where !taken.contains(w.name) && !confirmed.contains(w.name)
            && !confirmed.contains(key(firstWord(spelling[w.name] ?? w.name))) {
            taken.insert(w.name)
            out[w.id] = spelled(spelling[w.name] ?? w.name, invitees: invitees)
        }
        return out
    }

    /// Every name seen in the window, most often seen first, his own left out: chips for the
    /// naming popover (after the invitees).
    public static func seen(_ sightings: [WindowSighting], own: Set<String>, invitees: [String] = []) -> [String] {
        var counts: [String: Int] = [:], spelling: [String: String] = [:]
        for s in sightings {
            for n in Set(s.names) where !isOwn(n, own: own) {
                counts[key(n), default: 0] += 1
                spelling[key(n)] = spelling[key(n)] ?? n
            }
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .map { spelled(spelling[$0.key] ?? $0.key, invitees: invitees) }
    }
}

extension WindowNames {
    /// What is worth keeping of a call's sightings: names that were the active speaker at least
    /// once, or that are invitees. Everything else read in the window (tabs, bookmarks, slide
    /// titles, chat) is dropped before anything is saved.
    public static func kept(_ sightings: [WindowSighting], invitees: [String] = []) -> [WindowSighting] {
        guard !sightings.isEmpty else { return [] }
        let active = Set(sightings.compactMap(\.active).map(key))
        let invited = Set(invitees.map(key)), invitedFirst = Set(invitees.map { key(firstWord($0)) })
        func keep(_ n: String) -> Bool {
            active.contains(key(n)) || invited.contains(key(n)) || (n.split(separator: " ").count > 1 && invitedFirst.contains(key(firstWord(n))))
        }
        return sightings.map { s in
            WindowSighting(time: s.time, names: s.names.filter(keep), active: s.active, meOnly: s.meOnly)
        }
    }

    /// Whether two names are the same person (case and accents aside, or one's first name).
    public static func same(_ a: String, _ b: String) -> Bool {
        key(a) == key(b) || key(firstWord(a)) == key(b) || key(a) == key(firstWord(b))
    }

    /// window-names.json in a call's folder.
    public static func file(in folder: URL) -> URL { folder.appendingPathComponent("window-names.json") }

    public static func load(from folder: URL) -> [WindowSighting] {
        guard let data = try? Data(contentsOf: file(in: folder)) else { return [] }
        return (try? JSONDecoder().decode([WindowSighting].self, from: data)) ?? []
    }

    public static func save(_ sightings: [WindowSighting], to folder: URL) {
        guard let data = try? JSONEncoder().encode(sightings) else { return }
        try? data.write(to: file(in: folder), options: .atomic)
    }
}
