import Foundation
import Security

/// Whose Mochi this is: the Supabase project it syncs with and the person it writes notes for.
///
/// One app build serves everyone. Each owner has their own Supabase project (their database,
/// sign-in, Claude key and connector), set up from Mochi's Settings or with
/// supabase/new-backend.sh, and carried to their other devices as a server code. A fresh install
/// has none: it records and transcribes on its own and syncs nothing until it is set up.
/// the owner's devices, which signed in before servers existed, keep his project without asking.
/// Nothing here is secret: the publishable key only lets a device ask for a sign-in link.
public enum MochiServer {
    /// What a server code carries. Stored as JSON under one UserDefaults key.
    public struct Setup: Codable, Equatable, Sendable {
        public var url: String
        public var key: String
        /// The one email that can sign in to that project.
        public var email: String
        /// "Lena Park": how the summaries name the owner in full.
        public var name: String
        /// "Lena": what people call them, used in next steps and suggested tasks.
        public var short: String
        /// One line on their work, for the summary prompt ("runs a design studio"). May be empty.
        public var about: String

        public init(url: String, key: String, email: String, name: String, short: String, about: String) {
            self.url = url; self.key = key; self.email = email; self.name = name; self.short = short; self.about = about
        }
    }

    /// the owner's own project: the server his devices used before servers could be set.
    public static let legacy = Setup(url: "https://your-project-ref.supabase.co",
                                      key: "sb_publishable_example",
                                      email: "owner@example.com", name: "Sam Rivera", short: "Oli",
                                      about: "runs a small design studio")

    static let defaultsKey = "server"
    static let checkedKey = "serverChecked"
    /// Set when the owner picks a server (or none) themselves, so the repair below never overrides it.
    static let chosenKey = "serverChosen"
    /// Once: the repair for devices whose check was used up by a test run (see adoptLegacyOnce).
    static let repairedKey = "serverRepaired1"
    public static let codePrefix = "mochi-server:"

    /// The server this device syncs with, nil before it is set up.
    public static var current: Setup? {
        adoptLegacyOnce()
        guard let data = UserDefaults.standard.data(forKey: defaultsKey) else { return nil }
        return try? JSONDecoder().decode(Setup.self, from: data)
    }

    public static var isConfigured: Bool { current != nil }
    public static var isLegacyOwner: Bool { current?.url == legacy.url }

    public static var project: URL? { current.flatMap { URL(string: $0.url) } }
    public static var publishableKey: String? { current?.key }
    public static func function(_ name: String) -> URL? {
        project?.appendingPathComponent("functions/v1/\(name)")
    }

    /// The email the sign-in field starts with.
    public static var ownerEmail: String { current?.email ?? "" }
    /// Who the summaries are written for. Asked on first launch (and in Settings), so it works
    /// with no server at all; a server's own names fill in when nothing was typed. Empty: the
    /// summaries speak of "Me" only.
    public static var ownerName: String { local("ownerName") ?? current?.name ?? "" }
    public static var ownerShortName: String {
        let short = local("ownerShort") ?? (local("ownerName") == nil ? current?.short : nil) ?? ""
        return short.isEmpty ? firstName(ownerName) : short
    }
    public static var ownerAbout: String { local("ownerAbout") ?? current?.about ?? "" }

    /// Keeps what the owner typed about themselves on this device.
    public static func setProfile(name: String, short: String, about: String) {
        let d = UserDefaults.standard
        for (key, value) in [("ownerName", name), ("ownerShort", short), ("ownerAbout", about)] {
            let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if v.isEmpty { d.removeObject(forKey: key) } else { d.set(v, forKey: key) }
        }
    }

    public static func local(_ key: String) -> String? {
        UserDefaults.standard.string(forKey: key).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// Every name the owner goes by in summaries ("Me" is always them).
    public static var ownerNames: Set<String> {
        var names = self.names(of: current)
        for n in [ownerName, ownerShortName, firstName(ownerName)] where !n.isEmpty { names.insert(n) }
        return names
    }

    static func names(of setup: Setup?) -> Set<String> {
        guard let setup else { return ["Me"] }
        if setup.url == legacy.url { return ["Oli", "the owner", "Sam Rivera", "Me", "Olli", "Ollie"] }
        return Set(["Me", setup.name, setup.short, firstName(setup.name)].filter { !$0.isEmpty })
    }

    static func firstName(_ name: String) -> String {
        String(name.split(separator: " ").first ?? "")
    }

    /// Reads a server code ("mochi-server:" + base64url JSON). Nil when it is not one or is
    /// missing the address, key or email.
    public static func parse(_ code: String) -> Setup? {
        let trimmed = code.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix(codePrefix) else { return nil }
        var b64 = String(trimmed.dropFirst(codePrefix.count))
            .replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while b64.count % 4 != 0 { b64 += "=" }
        guard let data = Data(base64Encoded: b64), var setup = try? JSONDecoder().decode(Setup.self, from: data),
              let url = URL(string: setup.url), url.scheme == "https", url.host?.isEmpty == false,
              !setup.key.isEmpty, setup.email.contains("@") else { return nil }
        setup.url = setup.url.hasSuffix("/") ? String(setup.url.dropLast()) : setup.url
        setup.email = setup.email.lowercased()
        return setup
    }

    /// The code for a setup, the way new-backend.sh writes it.
    public static func code(for setup: Setup) -> String {
        let data = (try? JSONEncoder().encode(setup)) ?? Data()
        return codePrefix + data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// Points this device at a server, or at none. The caller signs out first: a session belongs
    /// to the server that issued it.
    public static func use(_ setup: Setup?) {
        UserDefaults.standard.set(true, forKey: checkedKey)
        UserDefaults.standard.set(true, forKey: chosenKey)
        if let setup, let data = try? JSONEncoder().encode(setup) {
            UserDefaults.standard.set(data, forKey: defaultsKey)
        } else {
            UserDefaults.standard.removeObject(forKey: defaultsKey)
        }
    }

    /// Once per device: a device that was already signed in, or synced with a key, before servers
    /// could be set is one of the owner's, so it keeps his project. Anything else starts with none.
    /// Test runs (MOCHI_ROOT) never read the real Keychain and never use up the check: they share
    /// the real app's defaults, and on 9 Dec 2026 release.sh's smoke launch of build 293 (MOCHI_ROOT
    /// set) marked the Mac mini as checked with no server, so its calls stopped syncing.
    static func adoptLegacyOnce() {
        guard ProcessInfo.processInfo.environment["MOCHI_ROOT"] == nil else { return }
        let d = UserDefaults.standard
        if !d.bool(forKey: checkedKey) {
            d.set(true, forKey: checkedKey)
            d.set(true, forKey: repairedKey)
            adoptIfSignedIn(d)
            return
        }
        // Devices whose check a test run used up: still signed in to the owner's project, no server,
        // and the owner never chose one. Once.
        guard !d.bool(forKey: repairedKey) else { return }
        d.set(true, forKey: repairedKey)
        guard !d.bool(forKey: chosenKey) else { return }
        adoptIfSignedIn(d)
    }

    private static func adoptIfSignedIn(_ d: UserDefaults) {
        guard d.data(forKey: defaultsKey) == nil,
              keychainHas("MOCHI_SESSION") || keychainHas("MOCHI_SYNC_TOKEN"),
              let data = try? JSONEncoder().encode(legacy) else { return }
        d.set(data, forKey: defaultsKey)
    }

    static func keychainHas(_ account: String) -> Bool {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                kSecAttrService as String: "mochi",
                                kSecAttrAccount as String: account,
                                kSecReturnAttributes as String: true]
        var item: CFTypeRef?
        return SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess
    }
}
