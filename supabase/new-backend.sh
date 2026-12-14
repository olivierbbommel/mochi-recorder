#!/usr/bin/env bash
# Set up a fresh Supabase project as someone's own Mochi server, fully separate from the owner's:
# their own database, sign-in, Claude key and connector. Run it once, on a Mac, against a NEW,
# empty project they made in their own Supabase account:
#
#   SUPABASE_PAT=sbp_... ./supabase/new-backend.sh <project ref>
#
#   SUPABASE_PAT       a personal access token of the project's owner (supabase.com/dashboard/account/tokens).
#                      Revoke it afterwards if you like: the app never uses it.
#
# It asks for the owner's email and name, then: runs the migrations, deploys mochi-api and
# mochi-mcp, sets their secrets, lets only that email sign in, creates that user, and prints the
# server code to paste in Mochi > Settings > Account > Sync > Set Up. Mochi can also do all of this
# itself (Set Up a new server); this script is the same steps from a terminal. Nothing touches the owner's project.
set -euo pipefail
cd "$(dirname "$0")"

REF=${1:?usage: SUPABASE_PAT=... $0 <project ref>}
: "${SUPABASE_PAT:?set SUPABASE_PAT to the Supabase access token of the project owner}"
[ "$REF" != your-project-ref ] || { echo "That is the owner's own project. Use a new one." >&2; exit 1; }
API=https://api.supabase.com/v1/projects/$REF
URL=https://$REF.supabase.co
auth=(-H "Authorization: Bearer $SUPABASE_PAT")

read -rp "Owner's email (the only one that can sign in): " EMAIL
read -rp "Owner's full name (e.g. Lena Park): " NAME
read -rp "What they go by (e.g. Lena): " SHORT
read -rp "One line on their work, for the summaries (e.g. runs a design studio), or leave empty: " ABOUT
EMAIL=$(printf %s "$EMAIL" | tr '[:upper:]' '[:lower:]' | tr -d ' ')
case "$EMAIL" in *@*) ;; *) echo "That is not an email." >&2; exit 1 ;; esac

echo "== keys"
KEYS=$(curl -sf "${auth[@]}" "$API/api-keys?reveal=true")
# The legacy service_role key, or a new secret key where legacy keys are switched off.
SERVICE=$(printf %s "$KEYS" | python3 -c "import json,sys; ks=json.load(sys.stdin); print(next((k['api_key'] for k in ks if k['name']=='service_role'), None) or next(k['api_key'] for k in ks if k.get('type')=='secret'))")
SERVICE_AUTH=(-H "apikey: $SERVICE")
if [[ "$SERVICE" != sb_secret_* ]]; then SERVICE_AUTH+=(-H "Authorization: Bearer $SERVICE"); fi
PUBLISHABLE=$(printf %s "$KEYS" | python3 -c "import json,sys; print(next(k['api_key'] for k in json.load(sys.stdin) if k.get('type')=='publishable'))")

sql() {  # sql <file>: runs it in the project's database
  python3 -c "import json,sys; print(json.dumps({'query': open(sys.argv[1]).read()}))" "$1" \
    | curl -sf "${auth[@]}" -H "Content-Type: application/json" -X POST "$API/database/query" --data-binary @- >/dev/null
}

echo "== database"
EXISTING=$(curl -sf "${auth[@]}" -H "Content-Type: application/json" -X POST "$API/database/query" \
  --data '{"query":"select count(*) as n from information_schema.tables where table_schema = '"'"'public'"'"' and table_name = '"'"'meetings'"'"'"}')
case "$EXISTING" in *'"n":0'*) ;; *) echo "This project already has Mochi tables. Use a new, empty project." >&2; exit 1 ;; esac
for f in migrations/*.sql; do echo "   $f"; sql "$f"; done

echo "== functions"
for fn in mochi-api mochi-mcp; do
  # Both check the caller themselves (signed-in owner, or the connector key), so no JWT check.
  curl -sf "${auth[@]}" -X POST "$API/functions/deploy?slug=$fn" \
    -F "metadata={\"entrypoint_path\":\"index.ts\",\"name\":\"$fn\",\"verify_jwt\":false};type=application/json" \
    -F "file=@functions/$fn/index.ts;filename=index.ts" >/dev/null
  echo "   $fn"
done

echo "== secrets"
MCP=$(openssl rand -hex 32)
python3 - "$EMAIL" "$MCP" <<'PY' | curl -sf "${auth[@]}" -H "Content-Type: application/json" -X POST "$API/secrets" --data-binary @- >/dev/null
import json, sys
email, mcp = sys.argv[1:]
print(json.dumps([{"name": "MOCHI_OWNER_EMAIL", "value": email}, {"name": "MOCHI_MCP_TOKEN", "value": mcp}]))
PY

echo "== sign-in"
# The emailed link opens the app (mochi://auth); nobody can sign themselves up.
curl -sf "${auth[@]}" -H "Content-Type: application/json" -X PATCH "$API/config/auth" \
  --data '{"disable_signup": true, "uri_allow_list": "mochi://auth", "site_url": "mochi://auth"}' >/dev/null
python3 -c "import json,sys; print(json.dumps({'email': sys.argv[1], 'email_confirm': True}))" "$EMAIL" \
  | curl -s -o /dev/null -w "%{http_code}" "${SERVICE_AUTH[@]}" \
    -H "Content-Type: application/json" -X POST "$URL/auth/v1/admin/users" --data-binary @- \
  | grep -qE '^(200|201|422)$' || { echo "Could not create the user $EMAIL." >&2; exit 1; }

echo "== check"
STATUS=$(curl -s -o /dev/null -w "%{http_code}" -X POST "$URL/functions/v1/mochi-api" -H "Content-Type: application/json" --data '{"action":"keys"}')
[ "$STATUS" = 401 ] || { echo "mochi-api answered $STATUS to a stranger (expected 401)." >&2; exit 1; }

CODE=$(python3 - "$URL" "$PUBLISHABLE" "$EMAIL" "$NAME" "$SHORT" "$ABOUT" <<'PY'
import base64, json, sys
url, key, email, name, short, about = sys.argv[1:]
data = json.dumps({"url": url, "key": key, "email": email, "name": name, "short": short, "about": about}).encode()
print("mochi-server:" + base64.urlsafe_b64encode(data).decode().rstrip("="))
PY
)
cat <<EOF

Done. This Mochi server belongs to $EMAIL only.

1. In Mochi: Settings > Account > Sync > Set Up… > I have a server code, paste this code and Connect:

$CODE

2. Click the sign-in link Mochi emails you, on that Mac.
3. Settings > Transcription: paste the Claude API key (it is kept with this account, for the next Mac).
4. Claude connector (optional): Settings > General > Copy URL / Copy Key, then claude.ai > Settings >
   Connectors > Add custom connector, No sign-in, request header x-api-key = the key.
EOF
