// mochi-api: the apps' sync endpoint. Auth: a signed-in account ("Authorization: Bearer <access
// token>") whose email is MOCHI_OWNER_EMAIL, or (Macs set up before accounts) x-mochi-token equal
// to MOCHI_SYNC_TOKEN.
//   {action: "push", projects, meetings, tasks, events}  upserts; a task only wins when it is newer
//   {action: "pull", since}                               projects and tasks changed since `since`
//   Projects and tasks only win when newer; a project may carry a one-line note.
//   {action: "latest"}                                    the newest release and a 15 minute download link
//     Only for builds before the public GitHub feed (Updater.feed); release.sh still fills it.
//   {action: "keys"}                                      the keys that come with the account (Claude key,
//                                                         connector key), so signing in sets a new Mac up
//   {action: "save_key", name, value}                     keeps the Claude key with the account
//   In-person audio hand-off (iPhone -> the Mac that tells voices apart), private bucket "handoff":
//   {action: "audio_upload", id}                          a signed upload link for that recording's audio
//   {action: "audio_waiting"}                             ids waiting for the Mac (older than 7 days are deleted)
//   {action: "audio_download", id}                        a 15 minute download link
//   {action: "audio_done", id}                            deletes it: the audio only passes through
import { createClient } from "npm:@supabase/supabase-js@2.45.4";

const db = createClient(Deno.env.get("SUPABASE_URL")!, Deno.env.get("SUPABASE_SERVICE_ROLE_KEY")!);

const json = (body: unknown, status = 200) =>
  new Response(JSON.stringify(body), { status, headers: { "content-type": "application/json" } });

async function allowed(req: Request): Promise<boolean> {
  const legacy = req.headers.get("x-mochi-token");
  if (legacy && legacy === Deno.env.get("MOCHI_SYNC_TOKEN")) return true;
  const jwt = (req.headers.get("authorization") ?? "").replace(/^Bearer\s+/i, "").trim();
  if (!jwt) return false;
  const { data, error } = await db.auth.getUser(jwt);
  const owner = (Deno.env.get("MOCHI_OWNER_EMAIL") ?? "").toLowerCase();
  return !error && !!owner && data.user?.email?.toLowerCase() === owner;
}

async function latestRelease(): Promise<Response> {
  const { data: file, error } = await db.storage.from("releases").download("mochi/latest.json");
  if (error || !file) return json({ release: null });
  const release = JSON.parse(await file.text());
  const { data: signed } = await db.storage.from("releases").createSignedUrl(release.path, 900);
  return json({ release: { ...release, url: signed?.signedUrl } });
}

Deno.serve(async (req) => {
  if (req.method !== "POST") return json({ error: "POST only" }, 405);
  const body = await req.json().catch(() => ({}));
  if (!(await allowed(req))) return json({ error: "unauthorized" }, 401);

  if (body.action === "push") {
    if (body.projects?.length) {
      // Like tasks, a project only wins when its edit is newer (or equally new), so one device's
      // older copy never undoes a note or a rename made on another.
      const ids = body.projects.map((p: { id: string }) => p.id);
      const { data: existing } = await db.from("projects").select("id, updated_at").in("id", ids);
      const known = new Map((existing ?? []).map((p) => [p.id, Date.parse(p.updated_at)]));
      const newer = body.projects.filter((p: { id: string; updated_at: string }) =>
        !known.has(p.id) || Date.parse(p.updated_at) >= (known.get(p.id) ?? 0));
      if (newer.length) {
        const { error } = await db.from("projects").upsert(newer);
        if (error) return json({ error: error.message }, 500);
      }
    }
    if (body.meetings?.length) {
      // A deleted call stays deleted, and an older copy never overwrites a newer one.
      const ids = body.meetings.map((m: { id: string }) => m.id);
      const { data: existing } = await db.from("meetings").select("id, updated_at, deleted").in("id", ids);
      const known = new Map((existing ?? []).map((m) => [m.id, m]));
      const newer = body.meetings.filter((m: { id: string; updated_at: string }) => {
        const k = known.get(m.id);
        return !k || (!k.deleted && Date.parse(m.updated_at) >= Date.parse(k.updated_at));
      });
      if (newer.length) {
        const { error } = await db.from("meetings").upsert(newer);
        if (error) return json({ error: error.message }, 500);
      }
    }
    if (body.tasks?.length) {
      const ids = body.tasks.map((t: { id: string }) => t.id);
      const { data: existing } = await db.from("tasks").select("id, updated_at").in("id", ids);
      const known = new Map((existing ?? []).map((t) => [t.id, Date.parse(t.updated_at)]));
      const newer = body.tasks.filter((t: { id: string; updated_at: string }) =>
        !known.has(t.id) || Date.parse(t.updated_at) > (known.get(t.id) ?? 0));
      if (newer.length) {
        const { error } = await db.from("tasks").upsert(newer);
        if (error) return json({ error: error.message }, 500);
      }
    }
    if (body.events) {
      await db.from("calendar_events").delete().neq("id", "");
      if (body.events.length) {
        const { error } = await db.from("calendar_events").insert(body.events);
        if (error) return json({ error: error.message }, 500);
      }
    }
    return json({ ok: true, at: new Date().toISOString() });
  }

  if (body.action === "pull") {
    const since = body.since ?? "1970-01-01T00:00:00Z";
    const [tasks, projects, meetings, events] = await Promise.all([
      db.from("tasks").select("*").gt("updated_at", since),
      db.from("projects").select("*").gt("updated_at", since),
      db.from("meetings").select("*").gt("updated_at", since).order("updated_at").limit(50),
      // Upcoming meetings come from the Macs' calendars; the iPhone shows them.
      db.from("calendar_events").select("*").gte("ends_at", new Date().toISOString()).order("starts_at"),
    ]);
    const err = tasks.error ?? projects.error ?? meetings.error ?? events.error;
    if (err) return json({ error: err.message }, 500);
    // At most 50 meetings per pull; "at" then stops at the last one so the next pull continues.
    const full = (meetings.data ?? []).length === 50;
    const at = full ? meetings.data![49].updated_at : new Date().toISOString();
    return json({ tasks: tasks.data, projects: projects.data, meetings: meetings.data, events: events.data, at });
  }

  if (body.action === "keys") {
    const { data, error } = await db.from("account_keys").select("name, value");
    if (error) return json({ error: error.message }, 500);
    const keys: Record<string, string> = Object.fromEntries((data ?? []).map((r) => [r.name, r.value]));
    const mcp = Deno.env.get("MOCHI_MCP_TOKEN");
    if (mcp) keys.MOCHI_MCP_TOKEN = mcp;
    return json({ keys });
  }

  if (body.action === "save_key") {
    const name = String(body.name ?? "");
    const value = String(body.value ?? "").trim();
    if (name !== "ANTHROPIC_API_KEY" || !value.startsWith("sk-ant-") || value.length > 400) {
      return json({ error: "bad key" }, 400);
    }
    const { error } = await db.from("account_keys").upsert({ name, value, updated_at: new Date().toISOString() });
    if (error) return json({ error: error.message }, 500);
    return json({ ok: true });
  }

  if (body.action === "latest") return await latestRelease();

  if (typeof body.action === "string" && body.action.startsWith("audio_")) {
    const bucket = db.storage.from("handoff");
    const id = String(body.id ?? "");
    // Call ids look like 2026-11-17_154557: nothing else gets near a path.
    if (body.action !== "audio_waiting" && !/^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{6}$/.test(id)) {
      return json({ error: "bad id" }, 400);
    }
    const path = `audio/${id}.m4a`;
    if (body.action === "audio_upload") {
      await db.storage.createBucket("handoff", { public: false }).catch(() => {});
      await bucket.remove([path]);   // a resend replaces the old copy
      const { data, error } = await bucket.createSignedUploadUrl(path);
      if (error) return json({ error: error.message }, 500);
      return json({ url: data.signedUrl, token: data.token, path });
    }
    if (body.action === "audio_waiting") {
      const { data, error } = await bucket.list("audio", { limit: 100 });
      if (error) return json({ ids: [] });
      const week = Date.now() - 7 * 86_400_000;
      const stale = (data ?? []).filter((f) => f.created_at && Date.parse(f.created_at) < week).map((f) => `audio/${f.name}`);
      if (stale.length) await bucket.remove(stale);
      const ids = (data ?? []).filter((f) => !stale.includes(`audio/${f.name}`) && f.name.endsWith(".m4a"))
        .map((f) => f.name.replace(/\.m4a$/, ""));
      return json({ ids });
    }
    if (body.action === "audio_download") {
      const { data, error } = await bucket.createSignedUrl(path, 900);
      if (error) return json({ error: error.message }, 404);
      return json({ url: data.signedUrl });
    }
    if (body.action === "audio_done") {
      await bucket.remove([path]);
      return json({ ok: true });
    }
  }

  return json({ error: "unknown action" }, 400);
});
