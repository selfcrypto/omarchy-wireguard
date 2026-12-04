import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// WireGuard tunnels managed by NetworkManager: a bar icon (green while a
// tunnel is up) with a panel for switching tunnels, live transfer and exit-IP
// verification. Tunnels are discovered, not configured: every WireGuard
// connection profile NetworkManager knows is listed, so importing one with
// `nmcli connection import type wireguard file <name>.conf` is all it takes.
// The expected exit IP is the profile's peer endpoint, the public address a
// full-tunnel gateway gives you, and is only checked when it is an IP literal.
//
// One tunnel at a time by default (`exclusive`): bringing one up takes the
// others down first, because two full-tunnel gateways at once route each
// other's packets into the void. The `defaultTunnel` setting names the one the
// power switch, a right-click on the icon and the IPC `on` call bring up: star
// a row (or press d while connected), which stores its UUID, or
// `omarchy bar set <id> defaultTunnel <uuid or name>`.
//
// A profile is identified by its NetworkManager UUID everywhere: state,
// actions and every helper call. Names are only shown, because two profiles
// can share one. An IPC caller may give a name; it is resolved through the
// last discovery and refused when no profile or more than one has it.
//
// Every action ends in a toast (`notifications`, on by default): a connect is
// announced with the exit IP once it has been fetched (and flagged when an
// IP-literal endpoint does not match it, the same verdict the panel shows),
// a disconnect plainly, a failure as critical.
//
// Everything runs as the user: nmcli for profiles, state and up/down (allowed
// for the active local session by NetworkManager's default policy),
// /sys/class/net for byte counters, one HTTPS request to Cloudflare for the
// exit IP. All of it goes through wg-helper.sh, one supervised process per
// operation: `timeout -k 3 <deadline> sh wg-helper.sh <command> args...`, so
// every call has a wall-clock deadline over its whole process group, fixed
// argv, and output that is validated and bounded before it gets here (profile
// count, name and host length, interface-name syntax, one canonical IPv4).
// The widget re-checks what it parses and treats every string that came from
// NetworkManager or the network as plain text of bounded length.
Panel {
  id: root
  moduleName: "io.github.selfcrypto.wireguard"
  ipcTarget: "io.github.selfcrypto.wireguard"
  manageIpc: false

  // Straight from NetworkManager: [{ uuid, name, active, iface, host, since }].
  property var tunnels: []
  property bool discovered: false
  // The last discovery failed (nmcli error, deadline, unreadable reply):
  // `tunnels` is the last good snapshot and may be out of date.
  property bool listFailed: false

  // Limits, mirrored in wg-helper.sh: what is accepted from the helper and
  // what is handed to text sinks and IPC callers.
  readonly property int maxProfiles: 32
  readonly property int maxNameChars: 256
  readonly property int maxLabelChars: 64      // a name as displayed
  readonly property int maxLineChars: 300      // a tooltip, hero line or toast
  readonly property int maxIpcChars: 32768     // a plain-text IPC reply
  // The IPC `list` reply. Worst case of the limits here, in JSON characters:
  // a name is 256 UTF-16 units of 6 characters each (a lone surrogate is
  // written \udXXX) = 1,536, an interface 15 × 6 = 90, a host 253, a UUID 36,
  // `since` 24 (the longest number JSON writes), keys and quotes 65: 2,004 per
  // tunnel. tunnels 32 × 2,004 + 33 = 64,161; active 32 × 1,538 + 33 = 49,249;
  // activeUuids 32 × 38 + 33 = 1,249; default name 1,538 and UUID 38; the
  // other keys and booleans 119. Total 116,354, checked by
  // tests/panel-logic-test.js; 131,072 leaves room for one more field.
  readonly property int maxListChars: 131072
  // The result line of `up`: at most 31 previous tunnels of 37 characters
  // (+ or - and a UUID), 30 spaces and the newline.
  readonly property int maxResultChars: 1178

  readonly property string helper: decodeURIComponent(String(Qt.resolvedUrl("wg-helper.sh")).replace(/^file:\/\//, ""))
  // Every external command: deadline over the whole process group, then KILL.
  function supervised(seconds, args) {
    return ["timeout", "-k", "3", String(seconds), "sh", root.helper].concat(args)
  }

  function isIface(s) { return /^[^\/:\s\x00-\x1f\x7f]{1,15}$/.test(String(s)) && s !== "." && s !== ".." }
  function isHost(s) { return /^[\[\]A-Za-z0-9.:-]{1,253}$/.test(String(s)) }
  function isUuid(s) { return typeof s === "string" && /^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$/.test(s) }
  function isName(s) { return typeof s === "string" && s.length > 0 && s.length <= maxNameChars && !/[\x00-\x1f\x7f]/.test(s) }
  function clip(s, n) { s = String(s); return s.length > n ? s.slice(0, n - 1) + "…" : s }
  function label(name) { return clip(name, maxLabelChars) }
  function labels(names) { return clip(names.map(label).join(", "), maxLineChars) }
  readonly property bool exclusive: root.setting("exclusive", true) !== false
  readonly property bool notifications: root.setting("notifications", true) !== false
  readonly property var activeUuids: {
    var out = []
    for (var i = 0; i < tunnels.length; i++) if (tunnels[i].active) out.push(tunnels[i].uuid)
    return out
  }
  readonly property var activeNames: activeUuids.map(nameOf)
  readonly property string activeUuid: activeUuids.length ? activeUuids[0] : ""
  readonly property bool connected: activeUuid !== ""

  // The setting holds a UUID (what the star writes) or a name (what a user
  // may type; the first profile with it in NetworkManager's order). Validated
  // against the discovered profiles so a stale setting can never leave the
  // switch pointing at nothing; empty or unknown falls back to the first one.
  readonly property string defaultUuid: {
    var want = String(root.setting("defaultTunnel", ""))
    var t = tunnelByUuid(want)
    if (t) return t.uuid
    for (var i = 0; i < tunnels.length; i++) if (tunnels[i].name === want) return tunnels[i].uuid
    return tunnels.length ? tunnels[0].uuid : ""
  }
  readonly property string defaultName: nameOf(defaultUuid)
  // Default first, the rest in NetworkManager's order: the top row and "1"
  // are always the one that kicks in.
  readonly property var orderedTunnels: {
    var out = []
    for (var i = 0; i < tunnels.length; i++) if (tunnels[i].uuid === defaultUuid) out.push(tunnels[i])
    for (var j = 0; j < tunnels.length; j++) if (tunnels[j].uuid !== defaultUuid) out.push(tunnels[j])
    return out
  }
  property bool defaultSaving: false
  // The action in flight, so its toast can report what actually happened.
  property var pendingAction: null

  property bool busy: false
  property real rxBytes: -1
  property real txBytes: -1
  property real rxRate: 0
  property real txRate: 0
  // Last minute of rates, oldest first, for the traffic graph.
  readonly property int historyLength: 30
  property var rxHistory: []
  property var txHistory: []
  property double lastSampleMs: 0
  property string publicIp: ""
  property bool ipChecking: false
  property int nowTick: 0
  // Every change of the active tunnel (to another one or to none) starts a
  // new generation. A traffic sample or exit-IP lookup records the generation
  // and UUID it was started for, and its answer is dropped once either has
  // moved on, so nothing measured through one route is shown for another.
  property int connGen: 0
  property var trafficFor: null    // { gen, uuid, iface } of the sample in flight
  property var ipFor: null         // { gen, uuid } of the lookup in flight
  property bool ipOwed: false      // a lookup starts when the stale one has ended
  property string sampleIface: ""  // the interface rxBytes and txBytes were read from

  // Popup colors from the theme; the accent marks a live tunnel.
  readonly property color foreground: Commons.Color.popups.text
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Util.alpha(foreground, 0.72)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property color hoverFill: Style.hoverFillFor(foreground, accent)

  readonly property var activeInfo: {
    return tunnelByUuid(activeUuid)
  }
  readonly property double connSince: activeInfo ? activeInfo.since : 0
  readonly property bool hostIsIp: activeInfo !== null && isIpLiteral(activeInfo.host)
  // The exit IP must be the gateway's address; anything else is wrong.
  readonly property bool ipMismatch: connected && publicIp !== "" && hostIsIp && publicIp !== activeInfo.host
  readonly property bool ipVerified: connected && publicIp !== "" && hostIsIp && publicIp === activeInfo.host
  readonly property string sinceText: {
    var t = nowTick
    if (!connected || !connSince) return ""
    var s = Math.max(0, Math.floor(Date.now() / 1000 - connSince))
    if (s < 90) return " · just now"
    var m = Math.floor(s / 60)
    if (m < 60) return " · " + m + " min"
    return " · " + Math.floor(m / 60) + " h " + (m % 60) + " min"
  }

  function fmtRate(b) {
    if (b < 1024) return Math.round(b) + " B/s"
    if (b < 1048576) return (b / 1024).toFixed(b < 102400 ? 1 : 0) + " KB/s"
    return (b / 1048576).toFixed(1) + " MB/s"
  }

  function fmtBytes(b) {
    if (b < 0) return "0 B"
    if (b < 1024) return Math.round(b) + " B"
    if (b < 1048576) return (b / 1024).toFixed(1) + " KB"
    if (b < 1073741824) return (b / 1048576).toFixed(1) + " MB"
    return (b / 1073741824).toFixed(2) + " GB"
  }

  function refresh() { if (!statusProc.running) statusProc.running = true }

  function resetLiveStats() {
    connGen++
    rxBytes = -1
    txBytes = -1
    rxRate = 0
    txRate = 0
    rxHistory = []
    txHistory = []
    publicIp = ""
  }

  // The active tunnel changed: what was measured belongs to the old route.
  function connectionChanged() {
    resetLiveStats()
    if (opened) {
      sampleTraffic()
      checkIp()
    }
  }

  function isCurrent(run) { return run !== null && run.gen === connGen && run.uuid === activeUuid }

  // A sample still running for an older connection is stopped; the next tick
  // samples the current one.
  function sampleTraffic() {
    if (!connected || !isIface(activeInfo.iface)) return
    if (trafficProc.running) {
      if (!isCurrent(trafficFor) || trafficFor.iface !== activeInfo.iface) trafficProc.running = false
      return
    }
    trafficFor = { gen: connGen, uuid: activeUuid, iface: activeInfo.iface }
    trafficProc.command = supervised(5, ["stats", activeInfo.iface])
    trafficProc.running = true
  }

  // A rate needs both samples from one interface of the current connection.
  function takeTraffic(text) {
    var run = trafficFor
    if (!isCurrent(run) || !activeInfo || activeInfo.iface !== run.iface) return
    var lines = String(text).trim().split("\n")
    if (lines.length < 2) return
    var rx = Number(lines[0])
    var tx = Number(lines[1])
    if (!isFinite(rx) || !isFinite(tx) || rx < 0 || tx < 0) return
    var now = Date.now()
    if (rxBytes >= 0 && sampleIface === run.iface && now > lastSampleMs) {
      var dt = (now - lastSampleMs) / 1000
      rxRate = Math.max(0, (rx - rxBytes) / dt)
      txRate = Math.max(0, (tx - txBytes) / dt)
      rxHistory = rxHistory.concat([rxRate]).slice(-historyLength)
      txHistory = txHistory.concat([txRate]).slice(-historyLength)
    }
    rxBytes = rx
    txBytes = tx
    lastSampleMs = now
    sampleIface = run.iface
  }

  // A lookup still running for an older connection is stopped, and a fresh
  // one starts from ipEnded once it has exited (Quickshell's Process reads
  // `running` true until then).
  function checkIp() {
    if (ipProc.running) {
      if (!isCurrent(ipFor)) {
        ipOwed = true
        ipChecking = true
        ipProc.running = false
      }
      return
    }
    ipOwed = false
    ipFor = { gen: connGen, uuid: activeUuid }
    ipChecking = true
    ipProc.running = true
  }

  // The helper prints one canonical IPv4 address or nothing at all.
  function takeIp(text) {
    if (!isCurrent(ipFor)) return
    var ip = String(text).trim()
    publicIp = isIpLiteral(ip) ? ip : ""
  }

  function ipEnded() {
    ipChecking = false
    if (!ipOwed) return
    ipOwed = false
    if (opened) checkIp()
  }

  // False when another action is still running, so nothing was started.
  function runAction(argv, action) {
    if (actionProc.running) return false
    busy = true
    pendingAction = action || null
    actionProc.command = argv
    actionProc.running = true
    return true
  }

  function tunnelByUuid(uuid) {
    if (!isUuid(uuid)) return null
    var u = uuid.toLowerCase()
    for (var i = 0; i < tunnels.length; i++) if (tunnels[i].uuid.toLowerCase() === u) return tunnels[i]
    return null
  }
  function nameOf(uuid) { var t = tunnelByUuid(uuid); return t ? t.name : "" }

  // An IPC argument: a UUID, or a name exactly one discovered profile has.
  // Returns { uuid } or { error } with the reply for the caller.
  function resolveTunnel(arg) {
    var s = String(arg)
    var t = tunnelByUuid(s)
    if (t) return { uuid: t.uuid }
    var hits = tunnels.filter(function(x) { return x.name === s })
    if (hits.length === 1) return { uuid: hits[0].uuid }
    if (hits.length === 0) return { error: "unknown tunnel: " + label(s) }
    return { error: "ambiguous name: " + label(s) + " is shared by " + hits.length + " profiles, use a UUID from list" }
  }

  // Canonical IPv4 only: four octets 0-255, no leading zeros.
  function isIpLiteral(s) { return /^((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)$/.test(String(s)) }

  // The endpoint a connect toast checks the exit IP against; empty when the
  // profile's endpoint is a hostname, which the panel does not verify either.
  function expectedHostFor(uuid) {
    var t = tunnelByUuid(uuid)
    return t && isIpLiteral(t.host) ? t.host : ""
  }

  // Detached (Util.execArgv: argv only, no shell re-tokenising) so a slow exit-IP
  // lookup never holds the panel and back-to-back actions never lose a toast;
  // still under its own `timeout`, so the lookup cannot outlive its deadline.
  // `code` is the helper's exit code, or 128 plus the signal when its
  // `timeout` was killed (the final KILL at the deadline arrives as a crash
  // exit with code 9, so 137). A failed switch exits 1 when no other tunnel
  // was active, 3 when the tunnels it took down are back up, 4 when one of
  // them is not, and 5 when the failed tunnel is still active (the others
  // then stay down). 6 and 7: the helper could not read the active tunnels,
  // or found more than the panel's deadline allows, and changed nothing.
  // 8: the query that confirms the final state failed, so the helper claims
  // nothing (for `up` and `down`) and the toast says so.
  // 124 and 128 or more mean the helper was stopped: it then restores in a
  // process of its own. 75: another change still held the lock (a restore
  // after a deadline, or another panel), so nothing ran. Which tunnels were
  // active before is known only to the helper: a toast names them from
  // `result` (parseResult of its output) and from nothing else, so a missing
  // or malformed line, or a stopped helper, gives a toast that names none.
  function notifyOutcome(action, ok, code, result) {
    if (!notifications || !action) return
    var held = ", another tunnel change is still running"
    if (action.kind === "connect") {
      if (!ok) {
        var name = label(action.name)
        var body = name + " failed to come up"
        var stopped = code === 124 || code >= 128
        var how = code === 124 || code === 137 ? " timed out" : " was interrupted"
        if (code === 75) body = name + " not connected" + held
        else if (code === 6) body = "Switch to " + name + " not attempted, active tunnels could not be read"
        else if (code === 7) body = "Switch to " + name + " not attempted, tunnel list out of date"
        else if (code === 8) body = name + " not confirmed, the tunnel state could not be read"
        else if (stopped) body = name + how + ", restoring the previous state"
        else if (code === 1 && action.exclusive) body = name + " failed to come up, left disconnected"
        else if (code === 3 && result && result.back.length) body = "Switch to " + name + " failed, back on " + namesOf(result.back)
        else if (code === 3) body = "Switch to " + name + " failed, previous tunnels back on"
        else if (code === 4 && result && result.missing.length) body = "Switch to " + name + " failed, "
          + (result.back.length ? "back on " + namesOf(result.back) + " (" + namesOf(result.missing) + " not confirmed back)"
            : namesOf(result.missing) + " not confirmed back")
        else if (code === 4) body = "Switch to " + name + " failed, previous tunnels not all confirmed back"
        else if (code === 5 && result && result.missing.length) body = name + " failed and could not be taken down, " + namesOf(result.missing) + " not restored"
        else if (code === 5) body = name + " failed and could not be taken down"
        Util.execArgv(supervised(5, ["notify", "critical", body]))
        return
      }
      var switched = result ? result.back.length + result.missing.length > 0 : action.switched
      var lead = (switched ? "Switched to " : "Connected to ") + label(action.name)
      Util.execArgv(supervised(15, ["notify-connect", lead, expectedHostFor(action.uuid)]))
      return
    }
    var names = labels(action.names)
    Util.execArgv(supervised(5, ok
      ? ["notify", "normal", "Disconnected from " + names]
      : ["notify", "critical", code === 75 ? names + " not brought down" + held
        : code === 8 ? names + " not confirmed down, the tunnel state could not be read"
        : "Could not bring down " + names]))
  }

  // The result line of `up`, parsed strictly: { back, missing } (UUIDs the
  // helper's last query showed active, and the others), or null when the
  // line is missing, too long or holds anything but +UUID and -UUID.
  function parseResult(text) {
    var s = String(text)
    if (s.length > maxResultChars || !/^[^\n]*\n$/.test(s)) return null
    var out = { back: [], missing: [] }
    var line = s.slice(0, -1)
    if (line === "") return out
    var parts = line.split(" ")
    if (parts.length > maxProfiles - 1) return null
    var seen = {}
    for (var i = 0; i < parts.length; i++) {
      var u = parts[i].slice(1)
      if (!/^[+-]/.test(parts[i]) || !isUuid(u) || seen[u.toLowerCase()]) return null
      seen[u.toLowerCase()] = true
      if (parts[i][0] === "+") out.back.push(u)
      else out.missing.push(u)
    }
    return out
  }

  // Names for UUIDs from the helper; one the last discovery does not know is
  // counted, never guessed.
  function namesOf(uuids) {
    var named = []
    var unknown = 0
    for (var i = 0; i < uuids.length; i++) {
      var n = nameOf(uuids[i])
      if (n) named.push(n)
      else unknown++
    }
    if (!named.length) return unknown + (unknown === 1 ? " other tunnel" : " other tunnels")
    return clip(labels(named) + (unknown ? " and " + unknown + " more" : ""), maxLineChars)
  }

  // UUIDs travel as arguments, never inside a script, and only UUIDs that
  // came out of the last discovery are ever passed on. In exclusive mode the
  // helper reads the tunnels to take down itself, under its lock, so a stale
  // or failed discovery cannot leave one out. The panel only bounds them by
  // the profiles it knows (`--max-others`), and the helper refuses a larger
  // set, so this deadline is computed for the worst case the helper accepts.
  // Returns "" when the action started, otherwise why not (the IPC reply).
  function connectTo(uuid) {
    var t = tunnelByUuid(uuid)
    if (!t) return "no tunnel"
    if (t.active) return "already active"
    var n = exclusive ? maxOthers() : 0
    var args = exclusive ? ["up", "--exclusive", "--max-others", String(n), t.uuid] : ["up", t.uuid]
    var others = exclusive ? activeUuids.filter(function(u) { return u !== t.uuid }) : []
    // The helper's own worst case is 90 s plus 40 s per previous tunnel
    // (each nmcli step and the lock under their own timeout, see
    // wg-helper.sh), so this deadline only fires when something outside
    // nmcli hangs. If it does, the helper's trap restores the others in a
    // process the final KILL does not reach, and that process keeps the
    // lock until it ends.
    return runAction(supervised(95 + 40 * n, args),
      { kind: "connect", uuid: t.uuid, name: t.name, switched: others.length > 0, exclusive: exclusive }) ? "" : "busy"
  }

  // The most previous tunnels an exclusive `up` may take down: every profile
  // of the last discovery but the target, at least 1 (a tunnel the list has
  // not caught up with), at most maxProfiles - 1 (what the helper accepts).
  function maxOthers() { return Math.min(maxProfiles - 1, Math.max(1, tunnels.length - 1)) }

  // The lock (10 s), a deactivation (15 s) per tunnel and one state check
  // (8 s): 18 + 15 N in the helper.
  function disconnectFrom(uuid) {
    var t = tunnelByUuid(uuid)
    if (!t) return "no tunnel"
    if (!t.active) return "not active"
    return runAction(supervised(35, ["down", t.uuid]), { kind: "disconnect", names: [t.name] }) ? "" : "busy"
  }

  function disconnectAll() {
    if (!connected) return "disconnected"
    return runAction(supervised(20 + 15 * activeUuids.length, ["down"].concat(activeUuids)),
      { kind: "disconnect", names: activeNames.slice() }) ? "" : "busy"
  }

  // IPC `on`, `off`, `up NAME` and `down NAME`: "ok" when the action started,
  // otherwise the reason nothing was started. What the helper then does is
  // reported by the toast.
  function ipcOn() { return connected ? "already connected" : (connectTo(defaultUuid) || "ok") }
  function ipcOff() { return listFailed && !connected ? "unavailable" : (disconnectAll() || "ok") }
  function ipcUp(arg) { var r = resolveTunnel(arg); return r.error ? r.error : (connectTo(r.uuid) || "ok") }
  function ipcDown(arg) { var r = resolveTunnel(arg); return r.error ? r.error : (disconnectFrom(r.uuid) || "ok") }

  function togglePower() { connected ? disconnectAll() : connectTo(defaultUuid) }

  // Persist through the shell's own writer so shell.json stays canonical; the
  // bar then pushes the new `settings` into this widget live, which is what
  // flips `defaultUuid`, so there is no local state to keep in sync. The
  // UUID is stored, so a profile that shares its name stays the default.
  function setDefault(uuid) {
    var t = tunnelByUuid(uuid)
    if (!t || t.uuid === defaultUuid || defaultProc.running) return
    defaultSaving = true
    defaultProc.command = ["timeout", "-k", "3", "15", "omarchy", "bar", "set", root.moduleName, "defaultTunnel", t.uuid]
    defaultProc.running = true
  }

  // The IPC `list` reply is never cut through: past maxListChars, tunnels are
  // dropped from the end (with their `active` entries) and `truncated` says
  // so. Zero tunnels always fit (one default name, at most 1,536 characters).
  function listReply(n) {
    var kept = tunnels.slice(0, n)
    var on = kept.filter(function(t) { return t.active })
    return JSON.stringify({ exclusive: exclusive, stale: listFailed, truncated: n < tunnels.length,
      defaultTunnel: defaultName, defaultUuid: defaultUuid,
      active: on.map(function(t) { return t.name }), activeUuids: on.map(function(t) { return t.uuid }), tunnels: kept })
  }
  function tunnelsJson() {
    for (var n = tunnels.length; n > 0; n--) {
      var s = listReply(n)
      if (s.length <= maxListChars) return s
    }
    return listReply(0)
  }
  // Plain-text replies only; JSON goes through tunnelsJson.
  function clipIpc(s) { return s.length > maxIpcChars ? s.slice(0, maxIpcChars) : s }

  // One poll for everything: every WireGuard profile, whether it is active,
  // its interface while it is up (for the byte counters), its peer endpoint
  // (expected exit IP) and its last activation time. The helper validates and
  // clips every field; it is checked again here before it is trusted.
  Process {
    id: statusProc
    command: root.supervised(10, ["list"])
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text)
        if (raw.length > root.maxIpcChars * 2) { root.listFailed = true; root.busy = false; return }
        var parsed
        try { parsed = JSON.parse(raw) } catch (e) { root.listFailed = true; root.busy = false; return }
        if (!Array.isArray(parsed)) { root.listFailed = true; root.busy = false; return }
        var list = []
        for (var i = 0; i < parsed.length && list.length < root.maxProfiles; i++) {
          var e = parsed[i]
          if (!e || !root.isName(e.name) || !root.isUuid(e.uuid)) continue
          if (list.some(function(x) { return x.uuid.toLowerCase() === e.uuid.toLowerCase() })) continue
          var since = Number(e.since)
          list.push({
            uuid: e.uuid,
            name: e.name,
            active: e.active === true,
            iface: root.isIface(e.iface) ? e.iface : "",
            host: root.isHost(e.host) ? e.host : "",
            since: isFinite(since) && since > 0 ? since : 0
          })
        }
        var previous = root.activeUuid
        root.tunnels = list
        root.discovered = true
        root.listFailed = false
        if (root.activeUuid !== previous) root.connectionChanged()
        root.busy = false
      }
    }
    // A failed helper prints nothing, so the parse above already keeps the
    // snapshot; this covers a reply cut short by a kill.
    onExited: (exitCode, exitStatus) => { if (exitCode !== 0 || exitStatus !== 0) root.listFailed = true }
  }

  Process {
    id: trafficProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.takeTraffic(text)
    }
  }

  Process {
    id: ipProc
    command: root.supervised(10, ["ip"])
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.takeIp(text)
    }
    onExited: root.ipEnded()
  }

  // The collector finishes before `exited` (Quickshell emits streamFinished
  // first), so the result line is complete when the toast is built.
  Process {
    id: actionProc
    stdout: StdioCollector {
      id: actionOut
      waitForEnd: true
    }
    onExited: (exitCode, exitStatus) => {
      var action = root.pendingAction
      root.pendingAction = null
      root.refresh()
      root.notifyOutcome(action, exitCode === 0 && exitStatus === 0, exitStatus === 0 ? exitCode : 128 + exitCode,
        exitStatus === 0 ? root.parseResult(actionOut.text) : null)
    }
  }

  Process {
    id: defaultProc
    onExited: root.defaultSaving = false
  }

  Timer {
    interval: Math.max(2, Number(root.setting("refreshIntervalSec", 3))) * 1000
    repeat: true
    running: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  Timer {
    interval: 2000
    repeat: true
    running: root.connected
    triggeredOnStart: true
    onTriggered: root.sampleTraffic()
  }

  Timer {
    interval: 30000
    repeat: true
    running: root.opened
    onTriggered: root.nowTick++
  }

  // `timeout` already ends every helper at its deadline; this is the belt to
  // its braces, so a poll that somehow never exits cannot stop refreshing.
  Timer {
    interval: 15000
    repeat: true
    running: true
    onTriggered: {
      if (statusProc.running) statusProc.running = false
      if (trafficProc.running) trafficProc.running = false
      if (ipProc.running) ipProc.running = false
    }
  }

  IpcHandler {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): string { root.refresh(); return "ok" }
    function status(): string { return root.listFailed ? "unavailable" : (root.connected ? root.clipIpc(root.activeNames.join(",")) : "disconnected") }
    function list(): string { return root.tunnelsJson() }
    function on(): string { return root.ipcOn() }
    // A stale snapshot with nothing active cannot say what to bring down.
    function off(): string { return root.ipcOff() }
    // NAME is a UUID or a name; an unknown or shared name is refused.
    function up(name: string): string { return root.ipcUp(name) }
    function down(name: string): string { return root.ipcDown(name) }
    function defaultTunnel(): string { return root.defaultName }
    function setDefault(name: string): string {
      var r = root.resolveTunnel(name)
      if (r.error) return r.error
      root.setDefault(r.uuid)
      return root.defaultUuid === r.uuid ? "ok" : "saving"
    }
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onOpenedChanged: if (opened) {
    refresh()
    sampleTraffic()
    checkIp()
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  // A key as printed on the keyboard, for the keys the panel answers to.
  component KeyCap: Rectangle {
    required property string label
    implicitWidth: Math.max(implicitHeight, capText.implicitWidth + Style.space(8))
    implicitHeight: capText.implicitHeight + Style.space(2)
    radius: Math.min(Style.cornerRadius, height / 2)
    color: "transparent"
    border.width: 1
    border.color: Util.alpha(root.foreground, 0.28)

    Text {
      id: capText
      anchors.centerIn: parent
      textFormat: Text.PlainText
      text: parent.label
      color: root.dim
      font.family: root.fontFamily
      font.pixelSize: Style.font.caption
    }
  }

  // The last minute of traffic: download as a filled accent area, upload as
  // a line, both on one scale so their sizes compare.
  component TrafficGraph: Canvas {
    id: graph
    readonly property var rx: root.rxHistory
    readonly property var tx: root.txHistory
    onRxChanged: requestPaint()
    onTxChanged: requestPaint()
    onWidthChanged: requestPaint()

    onPaint: {
      var ctx = getContext("2d")
      ctx.reset()
      var n = root.historyLength
      var peak = 1024
      for (var i = 0; i < rx.length; i++) peak = Math.max(peak, rx[i], tx[i] || 0)
      var step = width / (n - 1)
      function yOf(v) { return height - 1 - (height - 2) * v / peak }
      function xOf(i, len) { return width - (len - 1 - i) * step }

      ctx.strokeStyle = Util.alpha(root.foreground, 0.1)
      ctx.lineWidth = 1
      ctx.beginPath(); ctx.moveTo(0, height - 0.5); ctx.lineTo(width, height - 0.5); ctx.stroke()
      if (rx.length < 2) return

      ctx.beginPath()
      ctx.moveTo(xOf(0, rx.length), height)
      for (var j = 0; j < rx.length; j++) ctx.lineTo(xOf(j, rx.length), yOf(rx[j]))
      ctx.lineTo(width, height)
      ctx.closePath()
      ctx.fillStyle = Util.alpha(root.accent, 0.18)
      ctx.fill()

      ctx.beginPath()
      for (var k = 0; k < rx.length; k++) {
        if (k === 0) ctx.moveTo(xOf(k, rx.length), yOf(rx[k]))
        else ctx.lineTo(xOf(k, rx.length), yOf(rx[k]))
      }
      ctx.strokeStyle = root.accent
      ctx.lineWidth = 1.5
      ctx.stroke()

      ctx.beginPath()
      for (var m = 0; m < tx.length; m++) {
        if (m === 0) ctx.moveTo(xOf(m, tx.length), yOf(tx[m]))
        else ctx.lineTo(xOf(m, tx.length), yOf(tx[m]))
      }
      ctx.strokeStyle = Util.alpha(root.foreground, 0.6)
      ctx.lineWidth = 1
      ctx.stroke()
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰖂"
    active: root.connected
    activeColor: root.accent
    tooltipText: root.listFailed ? "WireGuard: status unavailable"
      : root.connected
      ? "WireGuard: " + root.labels(root.activeNames)
      : (root.defaultUuid !== ""
        ? "WireGuard: disconnected · right-click → " + root.label(root.defaultName)
        : "WireGuard: no profiles in NetworkManager")
    onPressed: function(buttonCode) {
      if (buttonCode === Qt.RightButton) root.togglePower()
      else if (buttonCode === Qt.MiddleButton) root.refresh()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(360))
    contentHeight: panel.fittedContentHeight(column.implicitHeight, Style.space(620))

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.close()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(t) {
        var n = parseInt(t, 10)
        if (t === "t" || t === "T") root.togglePower()
        else if (n >= 1 && n <= root.orderedTunnels.length) root.connectTo(root.orderedTunnels[n - 1].uuid)
        else if ((t === "d" || t === "D") && root.connected) root.setDefault(root.activeUuid)
        else if (t === "r" || t === "R") { root.refresh(); root.checkIp() }
      }

      Column {
        id: column
        width: parent.width
        spacing: Style.space(12)

        PanelHero {
          width: parent.width
          title: "WireGuard"
          meta: root.busy ? "Working…"
            : root.listFailed ? "Status unavailable"
            : (root.connected ? "Connected" + root.sinceText : "Disconnected")
          foreground: root.foreground
          fontFamily: root.fontFamily
          iconComponent: Component {
            Text {
              text: "󰖂"
              color: root.connected ? root.accent : root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.display
            }
          }
          trailingControl: Component {
            AccentSwitch {
              id: powerSwitch
              checked: root.connected
              busy: root.busy
              interactive: root.tunnels.length > 0
              foreground: root.foreground
              onToggled: root.togglePower()

              PanelToolTip {
                visible: powerSwitch.containsMouse
                text: root.connected ? "Disconnect" : "Connect to " + root.label(root.defaultName)
                fontFamily: root.fontFamily
              }
            }
          }
        }

        // The live connection: tunnel, a minute of traffic, the exit IP.
        Rectangle {
          width: parent.width
          height: liveColumn.implicitHeight + Style.space(24)
          radius: Style.cornerRadius
          color: Style.normalFillFor(root.foreground, root.accent)

          Column {
            id: liveColumn
            x: Style.space(12)
            y: Style.space(12)
            width: parent.width - Style.space(24)
            spacing: Style.space(10)

            RowLayout {
              width: parent.width
              spacing: Style.space(8)

              // Names and endpoints come from NetworkManager: plain text,
              // capped and elided, never auto-detected as rich text.
              Text {
                Layout.fillWidth: true
                text: root.connected ? root.labels(root.activeNames)
                  : (root.defaultUuid !== "" ? "Not connected. t connects " + root.label(root.defaultName) : "Not connected")
                textFormat: Text.PlainText
                color: root.connected ? root.foreground : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                font.bold: root.connected
                elide: Text.ElideRight
              }

              Text {
                visible: root.connected && root.activeInfo !== null && root.activeInfo.host !== ""
                text: root.activeInfo ? root.activeInfo.host : ""
                textFormat: Text.PlainText
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                elide: Text.ElideLeft
                Layout.maximumWidth: parent.width / 2
              }
            }

            TrafficGraph {
              visible: root.connected
              width: parent.width
              height: Style.space(56)
            }

            RowLayout {
              visible: root.connected
              width: parent.width
              spacing: Style.space(6)

              Text {
                text: "↓ " + root.fmtRate(root.rxRate)
                color: root.accent
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                font.bold: true
              }

              Text {
                text: root.fmtBytes(root.rxBytes)
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }

              Item { Layout.fillWidth: true }

              Text {
                text: "↑ " + root.fmtRate(root.txRate)
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                font.bold: true
              }

              Text {
                text: root.fmtBytes(root.txBytes)
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }

            RowLayout {
              width: parent.width
              spacing: Style.space(8)

              Text {
                text: "Exit IP"
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }

              Text {
                Layout.fillWidth: true
                text: root.ipChecking ? "checking…" : (root.publicIp !== "" ? root.publicIp : "unknown")
                textFormat: Text.PlainText
                color: root.ipMismatch ? root.urgent : root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                horizontalAlignment: Text.AlignRight
              }

              // What the exit IP says about the tunnel, in a key-cap frame.
              Rectangle {
                readonly property string verdict: !root.connected || root.publicIp === "" || root.ipChecking ? ""
                  : (!root.hostIsIp ? "not checked" : (root.ipMismatch ? "unexpected" : "verified"))
                visible: verdict !== ""
                implicitWidth: verdictText.implicitWidth + Style.space(10)
                implicitHeight: verdictText.implicitHeight + Style.space(4)
                radius: Math.min(Style.cornerRadius, height / 2)
                color: root.ipVerified ? Style.selectedAccentFill : "transparent"
                border.width: 1
                border.color: root.ipMismatch ? root.urgent : (root.ipVerified ? root.accent : Util.alpha(root.foreground, 0.28))

                Text {
                  id: verdictText
                  anchors.centerIn: parent
                  text: parent.verdict
                  color: root.ipMismatch ? root.urgent : (root.ipVerified ? root.accent : root.dim)
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }

                HoverHandler { id: verdictHover }
                PanelToolTip {
                  visible: verdictHover.hovered && !root.hostIsIp
                  text: "The endpoint is a host name, so there is no address to compare with"
                  fontFamily: root.fontFamily
                }
              }
            }
          }
        }

        Column {
          width: parent.width
          spacing: Style.space(6)

          PanelSectionHeader {
            text: "Tunnels"
            foreground: root.foreground
            fontFamily: root.fontFamily
          }

          Text {
            width: parent.width
            visible: root.discovered && root.tunnels.length === 0
            text: "No WireGuard profiles in NetworkManager.\nnmcli connection import type wireguard file <name>.conf"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            wrapMode: Text.WordWrap
            topPadding: Style.space(6)
            bottomPadding: Style.space(6)
          }

          Text {
            width: parent.width
            visible: !root.discovered
            text: root.listFailed ? "NetworkManager did not answer" : "Looking for WireGuard profiles…"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            topPadding: Style.space(6)
          }

          Rectangle {
            visible: root.tunnels.length > 0
            width: parent.width
            height: tunnelRows.implicitHeight
            radius: Style.cornerRadius
            color: Style.normalFillFor(root.foreground, root.accent)

            Column {
              id: tunnelRows
              width: parent.width

              Repeater {
                model: root.orderedTunnels
                delegate: Rectangle {
                  id: row
                  required property var modelData
                  required property int index
                  readonly property bool isActive: modelData.active
                  readonly property bool isDefault: modelData.uuid === root.defaultUuid
                  // The star sits on top of rowMouse; count its hover too so the
                  // highlight does not drop out while crossing it.
                  readonly property bool hovered: rowMouse.containsMouse || starMouse.containsMouse
                  width: tunnelRows.width
                  height: Style.space(48)
                  radius: Style.cornerRadius
                  color: row.hovered ? root.hoverFill : "transparent"

                  MouseArea {
                    id: rowMouse
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: row.isActive ? root.disconnectFrom(row.modelData.uuid) : root.connectTo(row.modelData.uuid)
                  }

                  RowLayout {
                    anchors.fill: parent
                    anchors.leftMargin: Style.space(8)
                    anchors.rightMargin: Style.space(10)
                    spacing: Style.space(8)

                    Rectangle {
                      Layout.preferredWidth: Style.space(30)
                      Layout.preferredHeight: Style.space(30)
                      radius: Style.cornerRadius
                      color: row.isActive ? Style.selectedAccentFill : Style.normalFillFor(root.foreground, root.accent)

                      Text {
                        anchors.centerIn: parent
                        text: "󰖂"
                        color: row.isActive ? root.accent : root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.icon
                      }
                    }

                    ColumnLayout {
                      Layout.fillWidth: true
                      spacing: 0

                      Text {
                        Layout.fillWidth: true
                        text: root.label(row.modelData.name)
                        textFormat: Text.PlainText
                        color: root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.body
                        font.bold: row.isActive
                        elide: Text.ElideRight
                      }

                      Text {
                        Layout.fillWidth: true
                        text: row.isActive ? "connected" : (row.modelData.host !== "" ? row.modelData.host : "no endpoint")
                        textFormat: Text.PlainText
                        color: row.isActive ? root.accent : root.dim
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.caption
                        elide: Text.ElideRight
                      }
                    }

                    KeyCap {
                      visible: row.index < 9
                      label: String(row.index + 1)
                    }

                    // A filled star marks the default; clicking a hollow star
                    // makes that row the default without touching the connection.
                    Text {
                      id: star
                      text: row.isDefault ? "󰓎" : "󰓒"
                      color: row.isDefault ? root.accent : (starMouse.containsMouse ? root.foreground : root.dim)
                      opacity: row.isDefault || starMouse.containsMouse ? 1.0 : 0.55
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body

                      MouseArea {
                        id: starMouse
                        anchors.fill: parent
                        anchors.margins: -Style.space(6)
                        hoverEnabled: true
                        cursorShape: row.isDefault ? Qt.ArrowCursor : Qt.PointingHandCursor
                        onClicked: root.setDefault(row.modelData.uuid)
                      }

                      PanelToolTip {
                        visible: starMouse.containsMouse
                        text: row.isDefault ? "Default tunnel" : (root.defaultSaving ? "Saving…" : "Make default")
                        fontFamily: root.fontFamily
                      }
                    }
                  }
                }
              }
            }
          }
        }

        PanelSeparator { width: parent.width; foreground: root.foreground }

        Flow {
          width: parent.width
          spacing: Style.space(6)

          Repeater {
            model: [{ key: "t", text: "connect" }, { key: "1–9", text: "tunnel" }, { key: "d", text: "default" }, { key: "r", text: "refresh" }]
            delegate: Row {
              id: hint
              required property var modelData
              spacing: Style.space(5)
              rightPadding: Style.space(8)

              KeyCap { label: hint.modelData.key }

              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: hint.modelData.text
                color: root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
              }
            }
          }
        }
      }
    }
  }
}
