#!/bin/sh
# DynamicMac installs this as a Claude Code hook. It notes what a session is doing in a small
# file and pings DynamicMac, which reads it. It runs on every tool call, so it stays tiny,
# and it always exits 0 so it can never block or fail Claude Code.
dir="$HOME/Library/Application Support/DynamicMac/claude"

# One awk pass reads every field (running plutil once per field took about 150 ms a call).
# Claude Code sends compact JSON with these keys ahead of the prompt and tool input, so the first
# match is the real one. The same text inside a prompt has escaped quotes and can't match.
fields=$(/usr/bin/awk '
function field(key,   v) {
    if (!match($0, "\"" key "\":\"([^\"\\\\]|\\\\.)*\"")) return ""
    v = substr($0, RSTART + length(key) + 4, RLENGTH - length(key) - 5)
    gsub(/\\\//, "/", v); gsub(/\\"/, "\"", v); gsub(/\\\\/, "\\", v)
    return v
}
NR == 1 {
    # Only the part before the prompt or tool data: a field missing up front is never taken from inside them.
    cut = length($0) + 1
    split("\"tool_input\": \"prompt\": \"tool_response\": \"message\":", stops, " ")
    for (i in stops) { p = index($0, stops[i]); if (p && p < cut) cut = p }
    $0 = substr($0, 1, cut - 1)
    printf "%s\n%s\n%s\n%s\n%s\n%s\n", field("session_id"), field("hook_event_name"), field("cwd"),
        field("transcript_path"), field("tool_name"), field("notification_type")
}')
{ read -r id; read -r event; read -r cwd; read -r transcript; read -r tool; read -r kind; } <<FIELDS
$fields
FIELDS
# The id becomes a file name, so only plain ids are accepted.
case "$id" in '' | *[!A-Za-z0-9_-]*) exit 0 ;; esac
case "$event" in PreToolUse | PostToolUse) ;; *) tool="" ;; esac
[ "$event" = Notification ] || kind=""

umask 077
/bin/mkdir -p "$dir" 2>/dev/null || exit 0
tmp="$dir/.$id.$$"
# One value per line: event, time, project folder, transcript, tool, notification kind.
printf '%s\n%s\n%s\n%s\n%s\n%s\n' "$event" "$(/bin/date +%s)" "$cwd" "$transcript" "$tool" "$kind" \
    >"$tmp" 2>/dev/null && /bin/mv -f "$tmp" "$dir/$id.state" 2>/dev/null
# notifyutil posts at once but then takes about 100 ms to exit, so don't wait for it. With its output
# detached, Claude Code doesn't wait for it either.
/usr/bin/notifyutil -p "user.uid.$(/usr/bin/id -u).local.dynamicmac.claude" </dev/null >/dev/null 2>&1 &
exit 0
