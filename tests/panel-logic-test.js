// Panel logic test: runs the real functions and bindings of Panel.qml under
// node, with Process objects stubbed the way Quickshell's Process behaves
// (src/io/process.cpp at 2b4501a: on finish `running` turns false, then the
// collector's streamFinished, then exited; `running = false` sends TERM and
// the process stays running until it ends). No npm packages, no network.
//
//   node tests/panel-logic-test.js
//
// Functions and `readonly property` bindings are cut out of Panel.qml by name.
// A name that is not found, or a cut that does not compile, fails the test:
// a renamed function breaks this test instead of silently testing nothing.
"use strict"
const fs = require("node:fs")
const path = require("node:path")
const vm = require("node:vm")
const assert = require("node:assert/strict")

const src = fs.readFileSync(path.join(__dirname, "..", "Panel.qml"), "utf8")

// From `start` (an opening brace), the index of its closing brace. Skips
// strings and // comments; a regex literal with an unbalanced brace would
// break it, and the cut then fails to compile.
function closeBrace(start) {
  let depth = 0
  let quote = null
  for (let j = start; j < src.length; j++) {
    const c = src[j]
    if (quote) {
      if (c === "\\") j++
      else if (c === quote) quote = null
      continue
    }
    if (c === "/" && src[j + 1] === "/") { j = src.indexOf("\n", j); if (j < 0) break; continue }
    if (c === '"' || c === "'" || c === "`") { quote = c; continue }
    if (c === "{") depth++
    else if (c === "}" && --depth === 0) return j
  }
  throw new Error("Panel.qml: unbalanced braces after offset " + start)
}

function functionSource(name) {
  const m = new RegExp("^  function " + name + "\\(", "m").exec(src)
  if (!m) throw new Error("Panel.qml: function " + name + " not found")
  return src.slice(m.index, closeBrace(src.indexOf("{", m.index)) + 1)
}

// `readonly property <type> name: <expression or { block }>` as a getter.
function bindingSource(name) {
  const m = new RegExp("^  readonly property \\w+ " + name + ": ", "m").exec(src)
  if (!m) throw new Error("Panel.qml: binding " + name + " not found")
  const at = m.index + m[0].length
  if (src[at] === "{") return "(function() " + src.slice(at, closeBrace(at) + 1) + ")"
  return "(function() { return " + src.slice(at, src.indexOf("\n", at)) + "\n})"
}

const functions = ["supervised", "isIface", "isHost", "isUuid", "isName", "isIpLiteral", "tunnelByUuid", "nameOf",
  "resetLiveStats", "connectionChanged", "isCurrent", "sampleTraffic", "takeTraffic", "checkIp", "takeIp", "ipEnded",
  "listReply", "tunnelsJson", "clip", "label", "labels", "resolveTunnel", "expectedHostFor", "runAction", "notifyOutcome",
  "connectTo", "maxOthers", "disconnectFrom", "disconnectAll", "ipcOn", "ipcOff", "ipcUp", "ipcDown",
  "parseResult", "namesOf"]
const bindings = ["maxProfiles", "maxNameChars", "maxLabelChars", "maxLineChars", "maxIpcChars", "maxListChars", "maxResultChars", "exclusive",
  "notifications", "activeUuids", "activeNames", "activeUuid", "connected", "defaultUuid", "defaultName", "activeInfo",
  "hostIsIp", "ipVerified", "ipMismatch"]

// The handlers in Panel.qml must call the functions tested here.
const wiring = [
  "if (root.activeUuid !== previous) root.connectionChanged()",
  "onStreamFinished: root.takeTraffic(text)",
  "onStreamFinished: root.takeIp(text)",
  "onExited: root.ipEnded()",
  "function list(): string { return root.tunnelsJson() }",
  "function on(): string { return root.ipcOn() }",
  "function off(): string { return root.ipcOff() }",
  "function up(name: string): string { return root.ipcUp(name) }",
  "function down(name: string): string { return root.ipcDown(name) }",
  "exitStatus === 0 ? root.parseResult(actionOut.text) : null)",
]

// Arrays made inside the vm context have another Array prototype, so
// compare their JSON instead of using deepEqual.
function same(a, b, msg) { assert.equal(JSON.stringify(a), JSON.stringify(b), msg) }

let passed = 0
let failed = 0
function check(name, fn) {
  try { fn(); passed++; console.log("ok   - " + name) } catch (e) { failed++; console.log("FAIL - " + name + "\n       " + String(e && e.message || e).split("\n").join("\n       ")) }
}

// A stub of Quickshell's Process: starts, stops (TERM) and finish(text).
function makeProc(onStream, onExited) {
  const p = { starts: 0, stops: 0, live: false, target: false, command: null }
  Object.defineProperty(p, "running", {
    get() { return this.live },
    set(v) {
      if (v && !this.live) { this.live = true; this.starts++ }
      else if (v) this.target = true
      else if (this.live) { this.target = false; this.stops++ }
    },
  })
  p.finish = function(text) {
    if (!this.live) throw new Error("finish() on a process that is not running")
    this.live = false
    onStream(text)
    onExited()
    if (this.target) { this.target = false; this.running = true }
  }
  return p
}

function makePanel(opts) {
  opts = opts || {}
  const settings = opts.settings || {}
  const ctx = {
    helper: "/plugin/wg-helper.sh",
    setting: (k, d) => (k in settings ? settings[k] : d),
    tunnels: [], listFailed: false, opened: true,
    rxBytes: -1, txBytes: -1, rxRate: 0, txRate: 0, rxHistory: [], txHistory: [], historyLength: 30,
    lastSampleMs: 0, publicIp: "", ipChecking: false,
    console,
  }
  ctx.root = ctx
  vm.createContext(ctx)
  for (const b of bindings) {
    Object.defineProperty(ctx, b, { get: vm.runInContext(bindingSource(b), ctx), configurable: true })
  }
  for (const f of functions) vm.runInContext(functionSource(f), ctx)
  // Plain properties the fix adds, with their QML initial values.
  /** @type {Array<[string, RegExp]>} */
  const plain = [["connGen", /property int connGen: (\d+)/], ["ipOwed", /property bool ipOwed: (\w+)/],
    ["sampleIface", /property string sampleIface: "(.*)"/]]
  for (const [name, re] of plain) {
    const m = re.exec(src)
    if (!m) throw new Error("Panel.qml: property " + name + " not found")
    ctx[name] = name === "connGen" ? Number(m[1]) : name === "ipOwed" ? m[1] === "true" : m[1]
  }
  for (const name of ["trafficFor", "ipFor"]) {
    if (!new RegExp("property var " + name + ": null").test(src)) throw new Error("Panel.qml: property " + name + " not found")
    ctx[name] = null
  }
  ctx.ipProc = makeProc((t) => ctx.takeIp(t), () => ctx.ipEnded())
  ctx.trafficProc = makeProc((t) => ctx.takeTraffic(t), () => {})
  ctx.actionProc = { running: false, command: null }
  ctx.toasts = []
  // The toast text: the body of `notify`, the lead of `notify-connect`.
  ctx.Util = { execArgv: (argv) => ctx.toasts.push(argv[6] === "notify-connect" ? argv[7] : argv[argv.length - 1]) }
  ctx.now = 1000000
  ctx.Date = { now: () => ctx.now }
  return ctx
}

const A = "aaaaaaaa-0000-4000-8000-00000000000a"
const B = "bbbbbbbb-0000-4000-8000-00000000000b"
const C = "cccccccc-0000-4000-8000-00000000000c"
function tunnel(uuid, name, active, iface, host) { return { uuid, name, active, iface: iface || "", host: host || "", since: 1700000000 } }

// What the discovery handler does with a new list.
function discover(p, list) {
  const previous = p.activeUuid
  p.tunnels = list
  if (p.activeUuid !== previous) p.connectionChanged()
}

check("Panel.qml handlers call the tested functions", () => {
  for (const w of wiring) assert.ok(src.includes(w), "missing in Panel.qml: " + w)
})

// Finding 6 of the 2026-12-04 Codex review.
check("exit IP: a lookup sent through A is not shown for B, and B gets its own", () => {
  const p = makePanel()
  discover(p, [tunnel(A, "a", true, "wg0", "198.51.100.1"), tunnel(B, "b", false, "wg1", "203.0.113.2")])
  p.checkIp()
  assert.equal(p.ipProc.starts, 1)
  discover(p, [tunnel(A, "a", false, "", "198.51.100.1"), tunnel(B, "b", true, "wg1", "198.51.100.1")])
  assert.equal(p.ipProc.stops, 1, "the lookup for A is stopped")
  assert.equal(p.ipChecking, true)
  p.ipProc.finish("198.51.100.1\n")
  assert.equal(p.publicIp, "", "A's answer is dropped")
  assert.equal(p.ipVerified, false, "no false verified")
  assert.equal(p.ipProc.starts, 2, "a fresh lookup starts for B")
  assert.equal(p.ipChecking, true)
  p.ipProc.finish("203.0.113.9\n")
  assert.equal(p.publicIp, "203.0.113.9")
  assert.equal(p.ipChecking, false)
  assert.equal(p.ipMismatch, true)
  assert.equal(p.ipProc.starts, 2)
})

check("exit IP: A, down, A again drops the first lookup (generation, same UUID)", () => {
  const p = makePanel()
  discover(p, [tunnel(A, "a", true, "wg0", "198.51.100.1")])
  p.checkIp()
  discover(p, [tunnel(A, "a", false, "", "198.51.100.1")])
  discover(p, [tunnel(A, "a", true, "wg0", "198.51.100.1")])
  p.ipProc.finish("192.0.2.7\n")
  assert.equal(p.publicIp, "")
  assert.equal(p.ipProc.starts, 2)
  p.ipProc.finish("198.51.100.1\n")
  assert.equal(p.publicIp, "198.51.100.1")
  assert.equal(p.ipVerified, true)
})

check("exit IP: a lookup for the current tunnel is not restarted", () => {
  const p = makePanel()
  discover(p, [tunnel(A, "a", true, "wg0", "198.51.100.1")])
  p.checkIp()
  p.checkIp()
  assert.equal(p.ipProc.stops, 0)
  p.ipProc.finish("198.51.100.1\n")
  assert.equal(p.publicIp, "198.51.100.1")
  assert.equal(p.ipProc.starts, 1)
  assert.equal(p.ipChecking, false)
})

check("exit IP: a switch while the panel is closed drops the answer and starts nothing", () => {
  const p = makePanel()
  discover(p, [tunnel(A, "a", true, "wg0", "198.51.100.1"), tunnel(B, "b", false, "wg1", "203.0.113.2")])
  p.checkIp()
  p.opened = false
  discover(p, [tunnel(A, "a", false, ""), tunnel(B, "b", true, "wg1", "203.0.113.2")])
  p.ipProc.finish("198.51.100.1\n")
  assert.equal(p.publicIp, "")
  assert.equal(p.ipChecking, false)
  assert.equal(p.ipProc.starts, 1)
})

check("traffic: a sample of A's interface is not shown or used as B's base", () => {
  const p = makePanel()
  discover(p, [tunnel(A, "a", true, "wg0"), tunnel(B, "b", false, "wg1")])
  p.sampleTraffic()
  p.trafficProc.finish("1000\n2000\n")
  p.now += 2000
  p.sampleTraffic()
  same(p.trafficProc.command.slice(-2), ["stats", "wg0"])
  discover(p, [tunnel(A, "a", false, ""), tunnel(B, "b", true, "wg1")])
  assert.equal(p.trafficProc.stops, 1, "A's sample in flight is stopped")
  p.trafficProc.finish("9000000\n9000000\n")
  assert.equal(p.rxBytes, -1, "A's late sample is dropped")
  same(p.rxHistory, [])
  p.now += 2000
  p.sampleTraffic()
  same(p.trafficProc.command.slice(-2), ["stats", "wg1"])
  p.trafficProc.finish("100\n200\n")
  assert.equal(p.rxBytes, 100)
  same(p.rxHistory, [], "first sample of B is a base, not a rate")
  p.now += 2000
  p.sampleTraffic()
  p.trafficProc.finish("2148\n4296\n")
  same(p.rxHistory, [1024])
  same(p.txHistory, [2048])
})

check("traffic: a new interface under the same UUID gives no rate across the two", () => {
  const p = makePanel()
  discover(p, [tunnel(A, "a", true, "wg0")])
  p.sampleTraffic()
  p.trafficProc.finish("5000\n5000\n")
  p.now += 2000
  p.sampleTraffic()
  discover(p, [tunnel(A, "a", true, "wg7")])
  p.trafficProc.finish("6000\n6000\n")
  assert.equal(p.rxBytes, 5000, "the sample of the old interface is dropped")
  p.now += 2000
  p.sampleTraffic()
  p.trafficProc.finish("10\n10\n")
  same(p.rxHistory, [], "no rate from wg0's counters to wg7's")
  assert.equal(p.rxBytes, 10)
})

// Finding 8 of the 2026-12-04 Codex review.
function fullSet(nameChar, ifaceChar, since) {
  const t = []
  for (let i = 0; i < 32; i++) {
    t.push({ uuid: "aaaaaaaa-0000-4000-8000-" + String(i).padStart(12, "0"), name: nameChar.repeat(256), active: true,
      iface: ifaceChar.repeat(15), host: "1".repeat(253), since })
  }
  return t
}

check("IPC list: 32 active profiles with names of 256 quotes parse whole", () => {
  const p = makePanel({ settings: { exclusive: false } })
  p.tunnels = fullSet('"', "w", 1700000000)
  const reply = p.tunnelsJson()
  const r = JSON.parse(reply)
  assert.equal(r.truncated, false)
  assert.equal(r.tunnels.length, 32)
  assert.equal(r.active.length, 32)
})

check("IPC list: the worst case the panel accepts fits under maxListChars", () => {
  // Every field at its limit with the character JSON.stringify expands most:
  // a lone surrogate (\udXXX, 6 characters) passes isName and isIface.
  const p = makePanel({ settings: { exclusive: false } })
  p.tunnels = fullSet("\ud800", "\ud800", 0.0000012345678901234567)
  for (const t of p.tunnels) {
    assert.ok(p.isName(t.name) && p.isIface(t.iface) && p.isHost(t.host) && p.isUuid(t.uuid))
  }
  p.listFailed = false
  const reply = p.tunnelsJson()
  console.log("       worst-case list reply: " + reply.length + " of " + p.maxListChars + " characters")
  assert.equal(reply.length, 116354, "the worst case in the maxListChars comment of Panel.qml")
  assert.ok(reply.length <= p.maxListChars)
  const r = JSON.parse(reply)
  assert.equal(r.truncated, false)
  assert.equal(r.tunnels.length, 32)
})

check("IPC list: past the ceiling, entries are dropped from the end and the reply says so", () => {
  const p = makePanel()
  p.tunnels = fullSet("\ud800", "\ud800", 1700000000)
  for (const limit of [20000, 3000]) {
    Object.defineProperty(p, "maxListChars", { get: () => limit, configurable: true })
    const reply = p.tunnelsJson()
    assert.ok(reply.length <= limit, reply.length + " > " + limit)
    const r = JSON.parse(reply)
    assert.equal(r.truncated, true)
    assert.ok(r.tunnels.length < 32)
    same(r.activeUuids, r.tunnels.filter((t) => t.active).map((t) => t.uuid))
    assert.equal(r.active.length, r.activeUuids.length)
    assert.equal(r.defaultUuid, p.tunnels[0].uuid)
  }
})

check("IPC list: the serializer never clips JSON text", () => {
  assert.ok(!/clipIpc/.test(functionSource("tunnelsJson") + functionSource("listReply")))
})

// Finding 1 of the second Codex review: the exclusive switch never passes the
// panel's cached list of active tunnels; the helper reads them under its lock.
check("exclusive connect: no cached tunnel in argv, bound and deadline from the profile count", () => {
  const p = makePanel()
  p.tunnels = [tunnel(A, "a", false), tunnel(B, "b", false)]
  p.listFailed = true
  assert.equal(p.connectTo(A), "")
  same(p.actionProc.command.slice(3), ["135", "sh", "/plugin/wg-helper.sh", "up", "--exclusive", "--max-others", "1", A])
  const q = makePanel()
  q.tunnels = [tunnel(A, "a", false), tunnel(B, "b", true), tunnel(C, "c", true), tunnel("dddddddd-0000-4000-8000-00000000000d", "d", false)]
  q.connectTo(A)
  same(q.actionProc.command.slice(3), ["215", "sh", "/plugin/wg-helper.sh", "up", "--exclusive", "--max-others", "3", A])
})

check("exclusive connect: the bound stays within what the helper accepts, deadline above its worst case", () => {
  const p = makePanel()
  p.tunnels = fullSet("a", "w", 0).map((t, i) => Object.assign(t, { active: i === 5 }))
  const n = p.maxOthers()
  assert.equal(n, 31)
  p.connectTo(p.tunnels[0].uuid)
  same(p.actionProc.command.slice(-5, -1), ["up", "--exclusive", "--max-others", "31"])
  assert.ok(Number(p.actionProc.command[3]) > 90 + 40 * n)
  const one = makePanel()
  one.tunnels = [tunnel(A, "a", false)]
  assert.equal(one.maxOthers(), 1, "a tunnel the list has not caught up with still fits")
})

check("non-exclusive connect: plain up of the target", () => {
  const p = makePanel({ settings: { exclusive: false } })
  p.tunnels = [tunnel(A, "a", false), tunnel(B, "b", true)]
  p.connectTo(A)
  same(p.actionProc.command.slice(3), ["95", "sh", "/plugin/wg-helper.sh", "up", A])
})

check("IPC on, up, down, off answer what happened instead of ok", () => {
  const p = makePanel()
  p.tunnels = [tunnel(A, "a", false), tunnel(B, "b", true)]
  assert.equal(p.ipcOn(), "already connected")
  assert.equal(p.ipcUp("b"), "already active")
  assert.equal(p.ipcUp("nope"), "unknown tunnel: nope")
  assert.equal(p.ipcDown("a"), "not active")
  p.actionProc.running = true
  assert.equal(p.ipcUp("a"), "busy")
  assert.equal(p.ipcOff(), "busy")
  p.actionProc.running = false
  assert.equal(p.ipcUp("a"), "ok")
  const none = makePanel()
  assert.equal(none.ipcOn(), "no tunnel")
  none.listFailed = true
  assert.equal(none.ipcOff(), "unavailable")
})

check("toasts: 6 and 7 say the switch was not attempted, 3 names no cached tunnel", () => {
  const p = makePanel()
  p.tunnels = [tunnel(A, "a", false), tunnel(B, "b", true), tunnel(C, "c", true)]
  const action = { kind: "connect", uuid: A, name: "a", switched: true, exclusive: true }
  p.notifyOutcome(action, false, 6)
  p.notifyOutcome(action, false, 7)
  p.notifyOutcome(action, false, 3, null)
  same(p.toasts, ["Switch to a not attempted, active tunnels could not be read",
    "Switch to a not attempted, tunnel list out of date", "Switch to a failed, previous tunnels back on"])
})

// Finding 3 of the second Codex review: toasts name what the helper verified.
const D = "dddddddd-0000-4000-8000-00000000000d"
check("result line: parsed strictly", () => {
  const p = makePanel()
  same(p.parseResult(""), null, "no output")
  same(p.parseResult("\n"), { back: [], missing: [] })
  same(p.parseResult("+" + B + " -" + C + "\n"), { back: [B], missing: [C] })
  for (const bad of ["+" + B, "+" + B + "\n\n", "+" + B + "  -" + C + "\n", "*" + B + "\n", "+" + B + " +" + B + "\n",
    "+" + B.toUpperCase() + " -" + B + "\n", "+bbbb\n", " +" + B + "\n", "+" + B + "\n" + "x".repeat(2000)]) {
    assert.equal(p.parseResult(bad), null, JSON.stringify(bad))
  }
  const most = Array.from({ length: 31 }, (_, i) => "+aaaaaaaa-0000-4000-8000-" + String(i).padStart(12, "0")).join(" ") + "\n"
  assert.equal(most.length, p.maxResultChars)
  assert.equal(p.parseResult(most).back.length, 31)
  assert.equal(p.parseResult("+aaaaaaaa-0000-4000-8000-999999999999 " + most), null, "32 tunnels")
})

check("toasts: 3, 4 and 5 name the verified tunnels, never the cached ones", () => {
  const p = makePanel()
  p.tunnels = [tunnel(A, "a", false), tunnel(B, "b", true), tunnel(C, "c", true)]
  const action = { kind: "connect", uuid: A, name: "a", switched: true, exclusive: true }
  p.notifyOutcome(action, false, 3, p.parseResult("+" + B + "\n"))
  p.notifyOutcome(action, false, 4, p.parseResult("+" + B + " -" + C + "\n"))
  p.notifyOutcome(action, false, 4, p.parseResult("-" + C + "\n"))
  p.notifyOutcome(action, false, 5, p.parseResult("-" + B + "\n"))
  p.notifyOutcome(action, false, 3, p.parseResult("+" + B + " +" + D + "\n"))
  p.notifyOutcome(action, false, 3, p.parseResult("+" + D + "\n"))
  p.notifyOutcome(action, false, 4, null)
  p.notifyOutcome(action, false, 5, null)
  p.notifyOutcome(action, false, 124, p.parseResult("+" + B + "\n"))
  same(p.toasts, ["Switch to a failed, back on b", "Switch to a failed, back on b (c not confirmed back)",
    "Switch to a failed, c not confirmed back", "a failed and could not be taken down, b not restored",
    "Switch to a failed, back on b and 1 more", "Switch to a failed, back on 1 other tunnel",
    "Switch to a failed, previous tunnels not all confirmed back", "a failed and could not be taken down",
    "a timed out, restoring the previous state"])
})

check("toasts: a success says switched only when the helper took a tunnel down", () => {
  const p = makePanel()
  p.tunnels = [tunnel(A, "a", false)]
  const action = { kind: "connect", uuid: A, name: "a", switched: false, exclusive: true }
  p.notifyOutcome(action, true, 0, p.parseResult("-" + B + "\n"))
  p.notifyOutcome(Object.assign({}, action, { switched: true }), true, 0, p.parseResult("\n"))
  same(p.toasts, ["Switched to a", "Connected to a"])
})

// Reviewer round on 1.3.3, finding 1: exit 8 (the final query failed) is
// neither a success nor a failure the helper verified.
check("toasts: 8 says the state is not confirmed, for up and down", () => {
  const p = makePanel()
  p.tunnels = [tunnel(A, "a", false), tunnel(B, "b", true)]
  p.notifyOutcome({ kind: "connect", uuid: A, name: "a", switched: true, exclusive: true }, false, 8, p.parseResult("-" + B + "\n"))
  p.notifyOutcome({ kind: "connect", uuid: A, name: "a", switched: false, exclusive: false }, false, 8, p.parseResult("\n"))
  p.notifyOutcome({ kind: "disconnect", names: ["b"] }, false, 8)
  same(p.toasts, ["a not confirmed, the tunnel state could not be read",
    "a not confirmed, the tunnel state could not be read", "b not confirmed down, the tunnel state could not be read"])
})

console.log(passed + " passed, " + failed + " failed")
process.exit(failed ? 1 : 0)
