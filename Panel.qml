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
// other's packets into the void. `defaultTunnel` is the one the power switch,
// a right-click on the icon and the IPC `on` call bring up: star a row (or
// press d while connected), or `omarchy bar set <id> defaultTunnel <name>`.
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

  // Straight from NetworkManager: [{ name, active, iface, host, since }].
  property var tunnels: []
  property bool discovered: false

  // Limits, mirrored in wg-helper.sh: what is accepted from the helper and
  // what is handed to text sinks and IPC callers.
  readonly property int maxProfiles: 32
  readonly property int maxNameChars: 256
  readonly property int maxLabelChars: 64      // a name as displayed
  readonly property int maxLineChars: 300      // a tooltip, hero line or toast
  readonly property int maxIpcChars: 32768     // an IPC reply

  readonly property string helper: decodeURIComponent(String(Qt.resolvedUrl("wg-helper.sh")).replace(/^file:\/\//, ""))
  // Every external command: deadline over the whole process group, then KILL.
  function supervised(seconds, args) {
    return ["timeout", "-k", "3", String(seconds), "sh", root.helper].concat(args)
  }

  function isIface(s) { return /^[^\/:\s]{1,15}$/.test(String(s)) && s !== "." && s !== ".." }
  function isHost(s) { return /^[\[\]A-Za-z0-9.:-]{1,253}$/.test(String(s)) }
  function isName(s) { return typeof s === "string" && s.length > 0 && s.length <= maxNameChars && !/[\x00-\x1f\x7f]/.test(s) }
  function clip(s, n) { s = String(s); return s.length > n ? s.slice(0, n - 1) + "…" : s }
  function label(name) { return clip(name, maxLabelChars) }
  function labels(names) { return clip(names.map(label).join(", "), maxLineChars) }
  readonly property bool exclusive: root.setting("exclusive", true) !== false
  readonly property bool notifications: root.setting("notifications", true) !== false
  readonly property var activeNames: {
    var out = []
    for (var i = 0; i < tunnels.length; i++) if (tunnels[i].active) out.push(tunnels[i].name)
    return out
  }
  readonly property string activeTunnel: activeNames.length ? activeNames[0] : ""
  readonly property bool connected: activeTunnel !== ""

  // Validated against the discovered profiles so a stale setting can never
  // leave the switch pointing at nothing; empty falls back to the first one.
  readonly property string defaultTunnel: {
    var want = String(root.setting("defaultTunnel", ""))
    for (var i = 0; i < tunnels.length; i++) if (tunnels[i].name === want) return want
    return tunnels.length ? tunnels[0].name : ""
  }
  // Default first, the rest in NetworkManager's order: the top row and "1"
  // are always the one that kicks in.
  readonly property var orderedTunnels: {
    var out = []
    for (var i = 0; i < tunnels.length; i++) if (tunnels[i].name === defaultTunnel) out.push(tunnels[i])
    for (var j = 0; j < tunnels.length; j++) if (tunnels[j].name !== defaultTunnel) out.push(tunnels[j])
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

  // Popup colors from the theme; the accent marks a live tunnel.
  readonly property color foreground: Commons.Color.popups.text
  readonly property color accent: Commons.Color.accent
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color dim: Util.alpha(foreground, 0.72)
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family
  readonly property color hoverFill: Style.hoverFillFor(foreground, accent)

  readonly property var activeInfo: {
    for (var i = 0; i < tunnels.length; i++) if (tunnels[i].name === activeTunnel) return tunnels[i]
    return null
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
    rxBytes = -1
    txBytes = -1
    rxRate = 0
    txRate = 0
    rxHistory = []
    txHistory = []
    publicIp = ""
  }

  function sampleTraffic() {
    if (!connected || trafficProc.running || !isIface(activeInfo.iface)) return
    trafficProc.command = supervised(5, ["stats", activeInfo.iface])
    trafficProc.running = true
  }

  function checkIp() {
    if (ipProc.running) return
    ipChecking = true
    ipProc.running = true
  }

  function runAction(argv, action) {
    if (actionProc.running) return
    busy = true
    pendingAction = action || null
    actionProc.command = argv
    actionProc.running = true
  }

  function knownTunnel(name) {
    for (var i = 0; i < tunnels.length; i++) if (tunnels[i].name === name) return true
    return false
  }

  // Canonical IPv4 only: four octets 0-255, no leading zeros.
  function isIpLiteral(s) { return /^((25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)\.){3}(25[0-5]|2[0-4]\d|1\d\d|[1-9]?\d)$/.test(String(s)) }

  // The endpoint a connect toast checks the exit IP against; empty when the
  // profile's endpoint is a hostname, which the panel does not verify either.
  function expectedHostFor(name) {
    for (var i = 0; i < tunnels.length; i++)
      if (tunnels[i].name === name && isIpLiteral(tunnels[i].host)) return tunnels[i].host
    return ""
  }

  // Detached (Util.execArgv: argv only, no shell re-tokenising) so a slow exit-IP
  // lookup never holds the panel and back-to-back actions never lose a toast;
  // still under its own `timeout`, so the lookup cannot outlive its deadline.
  // `code` is the helper's exit code, -1 when it did not exit normally. A
  // failed switch exits 3 when the tunnels it took down are back up and 4
  // when one of them is not.
  function notifyOutcome(action, ok, code) {
    if (!notifications || !action) return
    if (action.kind === "connect") {
      if (!ok) {
        var others = action.others || []
        var body = label(action.name) + " failed to come up, left disconnected"
        if (code === 3 && others.length) body = label(action.name) + " failed to come up, back on " + labels(others)
        else if (code === 4 && others.length === 1) body = label(action.name) + " failed to come up and " + labels(others) + " could not be restored, disconnected"
        else if (code === 4 && others.length) body = label(action.name) + " failed to come up and not all of " + labels(others) + " could be restored"
        Util.execArgv(supervised(5, ["notify", "critical", body]))
        return
      }
      var lead = (action.switched ? "Switched to " : "Connected to ") + label(action.name)
      Util.execArgv(supervised(15, ["notify-connect", lead, expectedHostFor(action.name)]))
      return
    }
    var names = labels(action.names)
    Util.execArgv(supervised(5, ok
      ? ["notify", "normal", "Disconnected from " + names]
      : ["notify", "critical", "Could not bring down " + names]))
  }

  // Names travel as arguments, never inside a script, and only names that
  // came out of the last discovery are ever passed on.
  function connectTo(name) {
    if (!knownTunnel(name) || name === activeTunnel) return
    var others = []
    if (exclusive) for (var i = 0; i < activeNames.length; i++) if (activeNames[i] !== name) others.push(activeNames[i])
    // Others down (10 s each), target up (20 s), a failed target down again
    // (10 s), the others up again (20 s each), plus 10 s of margin: the
    // deadline covers the worst case of a failed exclusive switch.
    runAction(supervised(40 + 30 * others.length, ["up", name].concat(others)),
      { kind: "connect", name: name, switched: others.length > 0, others: others })
  }

  function disconnectFrom(name) {
    if (activeNames.indexOf(name) === -1) return
    runAction(supervised(15, ["down", name]), { kind: "disconnect", names: [name] })
  }

  function disconnectAll() {
    if (!connected) return
    runAction(supervised(5 + 10 * activeNames.length, ["down"].concat(activeNames)),
      { kind: "disconnect", names: activeNames.slice() })
  }

  function togglePower() { connected ? disconnectAll() : connectTo(defaultTunnel) }

  // Persist through the shell's own writer so shell.json stays canonical; the
  // bar then pushes the new `settings` into this widget live, which is what
  // flips `defaultTunnel`, so there is no local state to keep in sync.
  function setDefault(name) {
    if (name === defaultTunnel || defaultProc.running || !knownTunnel(name)) return
    defaultSaving = true
    defaultProc.command = ["timeout", "-k", "3", "15", "omarchy", "bar", "set", root.moduleName, "defaultTunnel", name]
    defaultProc.running = true
  }

  // Bounded by construction (at most maxProfiles entries of capped fields);
  // the hard ceiling is there so no reply can grow past it regardless.
  function tunnelsJson() {
    return clipIpc(JSON.stringify({ exclusive: exclusive, defaultTunnel: defaultTunnel, active: activeNames, tunnels: tunnels }))
  }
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
        if (raw.length > root.maxIpcChars * 2) { root.busy = false; return }
        var parsed
        try { parsed = JSON.parse(raw) } catch (e) { root.busy = false; return }
        if (!Array.isArray(parsed)) { root.busy = false; return }
        var list = []
        for (var i = 0; i < parsed.length && list.length < root.maxProfiles; i++) {
          var e = parsed[i]
          if (!e || !root.isName(e.name)) continue
          var since = Number(e.since)
          list.push({
            name: e.name,
            active: e.active === true,
            iface: root.isIface(e.iface) ? e.iface : "",
            host: root.isHost(e.host) ? e.host : "",
            since: isFinite(since) && since > 0 ? since : 0
          })
        }
        var previous = root.activeTunnel
        root.tunnels = list
        root.discovered = true
        if (root.activeTunnel !== previous) {
          root.resetLiveStats()
          if (root.opened) {
            root.sampleTraffic()
            root.checkIp()
          }
        }
        root.busy = false
      }
    }
  }

  Process {
    id: trafficProc
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var lines = String(text).trim().split("\n")
        if (lines.length < 2) return
        var rx = Number(lines[0])
        var tx = Number(lines[1])
        if (!isFinite(rx) || !isFinite(tx) || rx < 0 || tx < 0) return
        var now = Date.now()
        if (root.rxBytes >= 0 && now > root.lastSampleMs) {
          var dt = (now - root.lastSampleMs) / 1000
          root.rxRate = Math.max(0, (rx - root.rxBytes) / dt)
          root.txRate = Math.max(0, (tx - root.txBytes) / dt)
          root.rxHistory = root.rxHistory.concat([root.rxRate]).slice(-root.historyLength)
          root.txHistory = root.txHistory.concat([root.txRate]).slice(-root.historyLength)
        }
        root.rxBytes = rx
        root.txBytes = tx
        root.lastSampleMs = now
      }
    }
  }

  // The helper prints one canonical IPv4 address or nothing at all.
  Process {
    id: ipProc
    command: root.supervised(10, ["ip"])
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var ip = String(text).trim()
        root.publicIp = root.isIpLiteral(ip) ? ip : ""
        root.ipChecking = false
      }
    }
    onExited: root.ipChecking = false
  }

  Process {
    id: actionProc
    onExited: (exitCode, exitStatus) => {
      var action = root.pendingAction
      root.pendingAction = null
      root.refresh()
      root.notifyOutcome(action, exitCode === 0 && exitStatus === 0, exitStatus === 0 ? exitCode : -1)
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
    function status(): string { return root.connected ? root.clipIpc(root.activeNames.join(",")) : "disconnected" }
    function list(): string { return root.tunnelsJson() }
    function on(): string { if (!root.connected) root.connectTo(root.defaultTunnel); return "ok" }
    function off(): string { root.disconnectAll(); return "ok" }
    function up(name: string): string { if (!root.knownTunnel(name)) return "unknown tunnel: " + name; root.connectTo(name); return "ok" }
    function down(name: string): string { root.disconnectFrom(name); return "ok" }
    function defaultTunnel(): string { return root.defaultTunnel }
    function setDefault(name: string): string { root.setDefault(name); return root.defaultTunnel === name ? "ok" : (root.knownTunnel(name) ? "saving" : "unknown tunnel: " + name) }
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
    tooltipText: root.connected
      ? "WireGuard: " + root.labels(root.activeNames)
      : (root.defaultTunnel !== ""
        ? "WireGuard: disconnected · right-click → " + root.label(root.defaultTunnel)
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
        else if (n >= 1 && n <= root.orderedTunnels.length) root.connectTo(root.orderedTunnels[n - 1].name)
        else if ((t === "d" || t === "D") && root.connected) root.setDefault(root.activeTunnel)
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
                text: root.connected ? "Disconnect" : "Connect to " + root.label(root.defaultTunnel)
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
                  : (root.defaultTunnel !== "" ? "Not connected. t connects " + root.label(root.defaultTunnel) : "Not connected")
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
            text: "Looking for WireGuard profiles…"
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
                  readonly property bool isDefault: modelData.name === root.defaultTunnel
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
                    onClicked: row.isActive ? root.disconnectFrom(row.modelData.name) : root.connectTo(row.modelData.name)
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
                        onClicked: root.setDefault(row.modelData.name)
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
