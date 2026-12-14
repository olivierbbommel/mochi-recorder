import Foundation
import MochiKit
import Security

/// Turns an empty Supabase project into someone's own Mochi server, from inside the app: the same
/// steps as supabase/new-backend.sh. Uses the owner's Supabase access token once and never stores
/// it. Everything goes to the Supabase Management API of the owner's own account.
///
/// The migrations and the two functions ship in Mochi.app (Contents/Resources/supabase, copied
/// by build.sh), so the app sets up exactly the server it was built for.
struct ServerSetup {
    struct Project: Identifiable, Hashable {
        var id: String          // the project ref
        var name: String
        var region: String
        var ready: Bool
    }

    struct Failure: LocalizedError {
        var message: String
        init(_ message: String) { self.message = message }
        var errorDescription: String? { message }
    }

    let token: String
    private let api = URL(string: "https://api.supabase.com/v1")!

    /// The owner's projects, newest first.
    func projects() async throws -> [Project] {
        let rows = try await get("projects") as? [[String: Any]] ?? []
        return rows.compactMap { r in
            guard let ref = r["id"] as? String ?? r["ref"] as? String else { return nil }
            return Project(id: ref, name: r["name"] as? String ?? ref, region: r["region"] as? String ?? "",
                           ready: (r["status"] as? String) == "ACTIVE_HEALTHY")
        }
        .filter { $0.id != URL(string: MochiServer.legacy.url)?.host?.components(separatedBy: ".").first }
    }

    /// Sets the project up for `owner` and returns its server code's setup. `step` reports each
    /// stage as it starts, in plain words.
    func run(on ref: String, owner: MochiServer.Setup, step: @MainActor (String) -> Void) async throws -> MochiServer.Setup {
        let project = "projects/\(ref)"
        let base = "https://\(ref).supabase.co"
        guard let files = Bundle.main.resourceURL?.appendingPathComponent("supabase"),
              FileManager.default.fileExists(atPath: files.path) else {
            throw Failure("This copy of Mochi has no server files. Use a Mochi built with build.sh.")
        }

        await step("Reading the project's keys")
        let keys = try await get("\(project)/api-keys?reveal=true") as? [[String: Any]] ?? []
        guard let publishable = keys.first(where: { $0["type"] as? String == "publishable" })?["api_key"] as? String else {
            throw Failure("The project has no publishable key yet. Wait until it is ready and try again.")
        }
        let service = keys.first(where: { $0["name"] as? String == "service_role" })?["api_key"] as? String
            ?? keys.first(where: { $0["type"] as? String == "secret" })?["api_key"] as? String
        guard let service else { throw Failure("The project has no secret key yet. Wait until it is ready and try again.") }

        // A setup that stopped halfway (a dropped connection, a project still starting) must be
        // able to run again: the first migration creates the tables and runs once, the later
        // ones only add what is missing.
        await step("Checking the project")
        let existing = try await post("\(project)/database/query",
                                      json: ["query": "select count(*) as n from information_schema.tables where table_schema = 'public' and table_name = 'meetings'"])
        let hasTables = ((existing as? [[String: Any]])?.first?["n"] as? Int ?? 0) > 0

        await step(hasTables ? "Updating the database" : "Creating the database")
        let migrations = try FileManager.default.contentsOfDirectory(at: files.appendingPathComponent("migrations"),
                                                                     includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "sql" }.sorted { $0.lastPathComponent < $1.lastPathComponent }
        for file in migrations where !(hasTables && file.lastPathComponent.hasPrefix("0001_")) {
            _ = try await post("\(project)/database/query", json: ["query": try String(contentsOf: file, encoding: .utf8)])
        }

        for fn in ["mochi-api", "mochi-mcp"] {
            await step("Deploying \(fn)")
            let source = try Data(contentsOf: files.appendingPathComponent("functions/\(fn)/index.ts"))
            try await deploy(fn, source: source, project: project)
        }

        await step("Setting the keys")
        // A connector key already there stays: a second run must not cut off a connector that
        // was added to Claude with it.
        let names = Set(((try? await get("\(project)/secrets")) as? [[String: Any]] ?? []).compactMap { $0["name"] as? String })
        var secrets = [["name": "MOCHI_OWNER_EMAIL", "value": owner.email]]
        if !names.contains("MOCHI_MCP_TOKEN") { secrets.append(["name": "MOCHI_MCP_TOKEN", "value": Self.randomKey()]) }
        _ = try await post("\(project)/secrets", json: secrets)

        await step("Allowing only \(owner.email) to sign in")
        _ = try await send("PATCH", "\(project)/config/auth",
                           json: ["disable_signup": true, "uri_allow_list": Account.callback, "site_url": Account.callback])
        var req = URLRequest(url: URL(string: base + "/auth/v1/admin/users")!)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(service, forHTTPHeaderField: "apikey")
        if !service.hasPrefix("sb_secret_") { req.setValue("Bearer \(service)", forHTTPHeaderField: "authorization") }
        req.httpBody = try JSONSerialization.data(withJSONObject: ["email": owner.email, "email_confirm": true])
        let (_, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        // 422: that user is there already (a second run).
        guard [200, 201, 422].contains(status) else { throw Failure("Could not add \(owner.email) as the user (\(status)).") }

        var setup = owner
        setup.url = base
        setup.key = publishable
        return setup
    }

    // MARK: HTTP

    private func get(_ path: String) async throws -> Any { try await send("GET", path, json: nil) }
    private func post(_ path: String, json: Any) async throws -> Any { try await send("POST", path, json: json) }

    private func send(_ method: String, _ path: String, json: Any?) async throws -> Any {
        var req = URLRequest(url: URL(string: api.absoluteString + "/" + path)!)
        req.httpMethod = method
        req.timeoutInterval = 60
        req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        if let json {
            req.setValue("application/json", forHTTPHeaderField: "content-type")
            req.httpBody = try JSONSerialization.data(withJSONObject: json)
        }
        return try await perform(req)
    }

    /// Edge Function deploy: multipart, metadata plus the one source file. Both functions check
    /// the caller themselves (the signed-in owner, or the connector key), so no JWT check.
    private func deploy(_ slug: String, source: Data, project: String) async throws {
        var req = URLRequest(url: URL(string: api.absoluteString + "/\(project)/functions/deploy?slug=\(slug)")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 120
        req.setValue("Bearer \(token)", forHTTPHeaderField: "authorization")
        let boundary = "mochi-\(UUID().uuidString)"
        req.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "content-type")
        let metadata = try JSONSerialization.data(withJSONObject: ["entrypoint_path": "index.ts", "name": slug, "verify_jwt": false])
        var body = Data()
        func part(_ header: String, _ data: Data) {
            body.append(Data("--\(boundary)\r\n\(header)\r\n\r\n".utf8))
            body.append(data)
            body.append(Data("\r\n".utf8))
        }
        part("Content-Disposition: form-data; name=\"metadata\"\r\nContent-Type: application/json", metadata)
        part("Content-Disposition: form-data; name=\"file\"; filename=\"index.ts\"\r\nContent-Type: application/typescript", source)
        body.append(Data("--\(boundary)--\r\n".utf8))
        req.httpBody = body
        _ = try await perform(req)
    }

    private func perform(_ req: URLRequest) async throws -> Any {
        let (data, response) = try await URLSession.shared.data(for: req)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(status) else {
            if status == 401 { throw Failure("Supabase did not accept that access token.") }
            let text = String(decoding: data, as: UTF8.self)
            throw Failure("Supabase answered \(status): \(text.prefix(200))")
        }
        return data.isEmpty ? [:] : ((try? JSONSerialization.jsonObject(with: data)) ?? [:])
    }

    static func randomKey() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}
