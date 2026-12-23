# Decisions

Append-only. One entry per decision a future session would otherwise re-litigate or silently
contradict. Newest last. Navigate by grepping titles or the index; never read this file in full.

Format:

```
## YYYY-MM-DD · short title
**Decision.** What was decided.
**Why.** The reason, briefly. Who asked, if someone did.
**Alternative rejected.** What was not chosen, and what it would have cost.
```

Titles are never changed once cited from another file.

## Index

- `Every external command through wg-helper.sh` · `CLAUDE.md`
- `Panel design shared with Power Saving` · `CLAUDE.md`
- `Failed switch restores the previous tunnels` · `docs/status.md`
- `Profiles by UUID, restore from state and through signals` · `docs/status.md`, `README.md`
- `Exclusive switch checks the previous tunnels are down first` · `docs/status.md`
- `Exit 5: the failed tunnel is still active` · `docs/status.md`
- `Failed discovery keeps the last snapshot` · `docs/status.md`, `README.md`
- `Interface names are JSON-escaped` · `docs/status.md`
- `The helper reads the previous tunnels itself` · `docs/status.md`, `README.md`
- `Toasts name tunnels from the helper's result line` · `docs/status.md`, `README.md`
- `Steps run without the lock and leave nothing behind` · `docs/status.md`, `README.md`
- `Outcomes only from a query that succeeded; listed is not activated` · `docs/status.md`, `README.md`
- `A query answer that is not whole is a failed query` · `docs/status.md`, `README.md`

## 2026-08-31 · Tunnels are discovered, not configured
**Decision.** Every WireGuard profile NetworkManager knows is listed; the plugin stores only the default tunnel's name.
**Why.** Importing a profile with `nmcli` is all a user should have to do.
**Alternative rejected.** A tunnel list in the plugin's settings: a second source of truth.

## 2026-08-31 · One tunnel at a time by default
**Decision.** `exclusive` (on by default) brings the other tunnels down before one comes up.
**Why.** Two full-tunnel gateways at once route each other's packets into nothing.
**Alternative rejected.** Leaving others up: broken routing with no visible cause.

## 2026-09-05 · Every external command through wg-helper.sh
**Decision.** One helper process per operation, `timeout -k 3` over its process group, fixed argv, output validated and clipped on both sides.
**Why.** Hardening for the marketplace: no hung process, no shell re-tokenising, no unbounded input from NetworkManager or the network.
**Alternative rejected.** Inline `sh -c` strings in QML: quoting bugs and no deadline.

## 2026-10-22 · Panel design shared with Power Saving
**Decision.** Same language as `omarchy-power-saving` 1.5.0: hero with the switch, one live card (tunnel, endpoint, a minute of traffic as a graph, rates, exit IP with a verified, unexpected or not checked tag), tunnels in one grouped list with icon tiles and number key caps, key-cap footer.
**Why.** Kike found both panels plain next to the top marketplace plugins and asked for the same treatment.
**Alternative rejected.** A separate design per plugin: two looks for one author's plugins.

## 2026-10-22 · Theme accent instead of green
**Decision.** A live tunnel is shown in `Commons.Color.accent`; the hard-coded `#7dc383` is gone.
**Why.** Colors must follow the active Omarchy theme; the theme exposes no green to plugins.
**Alternative rejected.** Keeping the green: clashes with themes whose accent is not green.

## 2026-10-22 · Preview with sample data
**Decision.** `preview.png` is a screenshot of the real panel fed sample tunnels and documentation IP ranges (203.0.113.0/24, 198.51.100.0/24), composed at 1920×960 like Power Saving's.
**Why.** A connected panel shows the graph; real tunnel names and addresses must not be published.
**Alternative rejected.** Kike's own tunnels: private addresses in a public image.

## 2026-11-22 · Switch with an accent track when on
**Decision.** The panel draws its own switch, `AccentSwitch.qml` (the same file as in `omarchy-power-saving`): size and off look of the shell's `ToggleSwitch`, solid accent track and a knob in the popup background color when on.
**Why.** Kike: the switch showed only a grey fill when on and he wants the theme accent. The stock switch takes its on color from the theme's `selected-color`, which the generated `shell.toml` writes as the foreground hex, so no property passed from outside changes it.
**Alternative rejected.** Setting `selected-color` in the user's `shell.toml`: changes every control of the shell and only on that machine.

## 2026-11-22 · Preview switches redrawn, not recaptured
**Decision.** For the accent switch, `preview.png` keeps the earlier capture and only its on switches were redrawn in place (accent `#7aa2f7` track, `#1a1b26` knob, the capture's Tokyo Night colors, same size and position).
**Why.** Nothing else in the panel changed, and a new capture needs the old theme and the demo state again.
**Alternative rejected.** A full recapture: same picture, at the cost of a theme switch and demo setup on Kike's desktop.

## 2026-12-03 · Failed switch restores the previous tunnels
**Decision.** `wg-helper.sh up NAME OTHER...` still brings the OTHERs down before NAME up. When NAME fails it is taken down and every OTHER whose down succeeded is brought up again, in order. Exit 1: failed with nothing taken down. Exit 3: failed, every OTHER back up. Exit 4: failed, at least one OTHER not back. The connect toast names the restored tunnels (3). On 4 it names the one previous tunnel as not restored, and with several it says that not all of them could be restored, because the exit code does not say which one failed. A helper killed by its `timeout` deadline restores nothing, as before this change. The `connectTo` deadline grows by 20 s per OTHER for the restore.
**Why.** A marketplace reviewer of 1.3.1 (#15658) found that a failed exclusive switch left the previous tunnel down, so traffic went out over the ordinary route.
**Alternative rejected.** Make-before-break (NAME up first, OTHERs down after): two profiles can share an interface name and then cannot be up together, so the switch would fail where it works today.

## 2026-12-04 · Profiles by UUID, restore from state and through signals
**Decision.** Every profile is identified by its NetworkManager UUID: `list` emits it, the panel keys state, rows, the default and actions on it, and the helper takes only UUIDs (`nmcli connection up|down uuid ...`, anything else exits 65). Names are only shown. IPC calls that take a name (`up`, `down`, `setDefault`) accept a UUID or a name; a name no profile has is refused as unknown, a name two or more profiles share is refused as ambiguous, with a pointer to the UUIDs in `list`. The `defaultTunnel` setting holds a UUID (what the star writes) or a name (first profile with it). For `up`, what to restore comes from `nmcli connection show --active` before the switch and after the failure, never from the exit code of a deactivation; exit 3 only when a final query shows every previous tunnel active, 4 otherwise, 1 when none was active before. A success is checked the same way before exit 0 (trusted only when the query itself fails). Every nmcli step runs under its own `timeout -k 3` in the background and is waited for, so a TERM, INT or HUP trap runs at once: it kills the step's process group and runs the restore as `timeout -k 3 (35 + 25 N) sh wg-helper.sh restore ...`, a process group of its own that the KILL following the outer TERM does not reach. The panel's deadline for `up` is 85 + 40 s per other tunnel (75 + 40 N until the precondition check below), above the helper's own worst case of 80 + 40 N, so it fires only when something outside nmcli hangs. This replaces "a helper killed by its deadline restores nothing" from the 2026-12-03 entry.
**Why.** Marketplace reviewer of 1.3.2 (#15658): a deactivation that timed out but happened was left out of the restore, an interrupted switch restored nothing, and display names can match several profiles.
**Alternative rejected.** A longer `-k` on the outer `timeout` so the restore can run inline: breaks the `timeout -k 3` rule. Picking the first profile for an ambiguous IPC name: acts on a tunnel the caller may not mean.

## 2026-12-04 · Exclusive switch checks the previous tunnels are down first
**Decision.** `wg-helper.sh up` queries the active connections after taking the OTHERs down. If one is still active, the target is not touched: the OTHERs that did go down are brought back and the helper exits 3 (every OTHER active again) or 4. When the query fails, the exit codes of the downs decide. Exit 0 needs the target active and every OTHER inactive in one query (trusted only when that query fails); anything else goes through the restore. The extra query adds 8 s to the worst case: 80 + 40 N in the helper, 85 + 40 N in the panel.
**Why.** Codex review of the branch (finding 1): a deactivation that failed was ignored, so a switch reported success with two full-tunnel gateways active.
**Alternative rejected.** Bringing the target up anyway and retrying the stuck down afterwards: two gateways are active in between, which is what exclusive mode exists to prevent.

## 2026-12-04 · Exit 5: the failed tunnel is still active
**Decision.** The restore after a failed `up` checks the target as well as the OTHERs. Contract of `wg-helper.sh up`: 0 target active and every OTHER inactive; 1 failed, no OTHER active before, target inactive; 3 failed, target inactive, every OTHER active again; 4 failed, target inactive, some OTHER not verified active; 5 failed and the target still active, OTHERs left down; 64/65 argument errors; 124 deadline. All from one query of the active connections; when that query fails, the exit codes of the downs and ups decide (a failed down of the target gives 5). Toasts: 1 "X failed to come up, left disconnected" (exclusive mode; "X failed to come up" otherwise), 3 "Switch to X failed, back on Y", 4 "Switch to X failed, Y not confirmed back", 5 "X failed and could not be taken down, Y not restored", 124/137 "X timed out, restoring Y" or "X timed out, taking it down", anything else "X failed to come up".
**Why.** Codex review of the branch (finding 2): the restore ignored the result of taking the failed target down, so exit 3 (or 1, "left disconnected") came with the target still active.
**Alternative rejected.** Reusing 4: the panel could not tell "a previous tunnel is not back" from "the failed one is still up" and would need a vague toast. Bringing the OTHERs back while the target stays up: two gateways at once, what exclusive mode exists to prevent.

## 2026-12-04 · Failed discovery keeps the last snapshot
**Decision.** `wg-helper.sh list` exits 1 and prints nothing when the nmcli discovery query fails; `[]` with exit 0 means only "no WireGuard profiles". The panel keeps its last tunnels on a failed or unreadable discovery and sets `listFailed`: the hero reads "Status unavailable", the bar tooltip "WireGuard: status unavailable", and before any discovery the list reads "NetworkManager did not answer". IPC: `status` answers `unavailable`, `list` adds `"stale": true`, `off` answers `unavailable` when the snapshot has nothing active and otherwise brings down what it shows (the helper checks the real state).
**Why.** Codex review of the branch (finding 4): the discovery pipeline dropped nmcli's exit code, so a failed query emptied the panel, showed disconnected and made `off` a no-op while a tunnel could be up.
**Alternative rejected.** Clearing the list on a failure: hides the controls of a tunnel that is probably still up. A new banner or row for the stale state: the hero line already carries the panel's state.

## 2026-12-04 · Interface names are JSON-escaped
**Decision.** In `list`, the interface name is unescaped from nmcli's terse form like the profile name, refused (emitted empty) when it holds a control character, and JSON-escaped (quote and backslash). The UUID and the host are not escaped: their validators only pass characters JSON never escapes, so a UUID with a quote drops the profile and a host with one is emitted empty. `tests/wg-helper-test.sh` covers a quote and a backslash in every string field.
**Why.** Codex review of the branch (finding 7): the kernel allows `"` in an interface name, `valid_iface` passed it, and one profile with `wg"0` broke the whole discovery reply.
**Alternative rejected.** Refusing quotes and backslashes in interface names: the kernel and NetworkManager accept them, so that profile would lose its traffic graph for no reason.

## 2026-12-04 · An interrupted step dies with its whole group; bash or dash only
**Decision.** The signal trap kills the running step with `kill -KILL -PGID` (no `--`), waits for its `timeout`, then polls `kill -0 -PGID` for up to 1 s before the restore starts. A plain `kill -KILL PID` remains as the fallback for a step killed before its `timeout` made its group. The helper needs bash or dash and GNU coreutils `timeout`; under BusyBox ash it exits 70 at once with a message on stderr. `tests/wg-helper-test.sh` passes under bash and dash (commands in `docs/runbooks/testing.md`).
**Why.** Codex review of the branch (finding 5): dash's `kill` refuses `--` before a negative PID ("Illegal number: -"), so only the step's `timeout` died, its `nmcli` lost its deadline and a slow activation landed after the restore had reported back on the previous tunnel. BusyBox ash prefers its own `timeout` applet, which returns 143 instead of 124 at the deadline.
**Alternative rejected.** Supporting BusyBox by calling `/usr/bin/timeout` by path: Omarchy is Arch, `/bin/sh` is bash and coreutils is always there, so the gain is nil and every call site would carry a path. Waiting longer than 1 s for the group: a process with a KILL pending runs no more code, and the wait eats the 3 s before the outer KILL.

## 2026-12-04 · One lock for every command that changes connections
**Decision.** `wg-helper.sh up`, `down` and `restore` take one `flock` on `omarchy-wireguard.lock` in `$XDG_RUNTIME_DIR` (when unset or not owned by the user, in `${XDG_CACHE_HOME:-~/.cache}/omarchy-wireguard`, created 0700) on fd 9 and hold it for their whole run. The lock is tried once, without waiting (`flock -n`, under `timeout -k 3 2`): when another process holds it the command exits 75 and touches nothing. The restore an interrupted `up` starts inherits fd 9 (`WG_HELPER_LOCKED=1` tells it so, and it checks the lock with `flock -n 9`), so the lock stays held after the outer KILL until the restore and every step it left dying are gone. `list`, `stats`, `ip` and the toasts never take it. Exit 70: no lock file, no `flock`, or BusyBox ash. The panel maps a crash exit of its `timeout` to 128 plus the signal (KILL gives 137, as in a shell), so a switch killed at its deadline says "X timed out, restoring Y" instead of "left disconnected"; any other signal says "X was interrupted, restoring Y". Exit 75 says "X not connected, another tunnel change is still running" or "X not brought down, another tunnel change is still running". Deadlines with the lock (10 s worst case, directory creation included): `up` 90 + 40 N in the helper and 95 + 40 N in the panel, `down` 18 + 15 N and 20 + 15 N (35 s for one tunnel), the restore after a signal 36 + 25 N, run under 40 + 25 N.
**Why.** Codex review of the branch (finding 3): the detached restore outlives the panel's process, and the panel serializes only through its own `actionProc`, so a new `up A` returned 0 and the old restore then brought B up: A and B active in exclusive mode. The KILL at the deadline reached Qt as a crash exit, which the panel passed as -1, so the toast said "left disconnected" while the restore ran.
**Alternative rejected.** A bounded wait for the lock (asked for in the brief): the waiting command carries others computed from the panel's snapshot before the restore, so once the wait ends it switches on stale state (a new `up A` with no others after the restore brought B back gives A and B). Refusing at once is truthful and the next poll shows the real state. Passing every known profile as OTHER instead, so the helper finds the real set: a failed first query then treats all of them as active and the restore would bring every profile up.

## 2026-12-04 · One scratch file next to the lock
**Decision.** The output of the active-connections query goes to `omarchy-wireguard.active` in the lock's directory, a fixed name written only by the lock holder, instead of a `mktemp` file per helper. The restore after an interruption inherits the lock and reuses the same file, and every lock holder removes it in its EXIT trap, so a helper killed by the outer KILL leaves nothing behind and at most this one file ever exists.
**Why.** Codex review of the branch (finding 9): only the interrupted helper's EXIT trap owned its `mktemp` file, the outer KILL skips that trap, and every interrupted switch left a file with active profile UUIDs in `/tmp`.
**Alternative rejected.** No file at all, with the query read through a command substitution: the shell holds a signal's trap until the substitution ends, up to 8 s, and the outer KILL comes 3 s after its TERM, so the restore would never start. Removing the file before the hand-off: the KILL can still land between the query and the hand-off.

## 2026-12-04 · Exit IP and traffic samples belong to one connection
**Decision.** Every change of the active tunnel (to another one or to none) increments `connGen` in `resetLiveStats`. `checkIp` and `sampleTraffic` record the generation and active UUID they start for (the sample also its interface), and `takeIp` and `takeTraffic` drop an answer once either has moved on. After a change, a lookup still running is stopped (`running = false`) and a fresh one starts from `ipEnded`, the `onExited` handler, because Quickshell's `Process` reads `running` true until the stopped process has exited and emits the collector's `streamFinished` before `exited`. A traffic sample still running for an older connection is stopped and the next 2 s tick samples the current one. A rate needs both samples from the same interface of the current connection. `tests/panel-logic-test.js` runs the real functions under node with `Process` stubs.
**Why.** Codex review of the branch (finding 6): `checkIp` refused to start while the previous lookup ran, and that lookup then wrote the old route's exit IP for the new tunnel, a false "verified" when it matched the new endpoint. A late traffic sample of the old interface became the base of the new tunnel's first rate.
**Alternative rejected.** Generation without the UUID, or the UUID alone: A, down, A again keeps the UUID, and a counter alone says nothing a reader can check. Restarting from `onStreamFinished`: it runs before `exited`, so the new run's `exited` handler would see the old one's. Keeping the stale lookup running and only dropping its answer: the new tunnel waits up to 10 s for its own.

## 2026-12-04 · IPC list is never cut through
**Decision.** `tunnelsJson` no longer goes through `clipIpc`. Its ceiling is `maxListChars`, 131,072 characters, above the worst case the panel accepts (116,354: 32 active profiles, every name 256 lone surrogates written as `\udXXX`, every interface 15 of them, hosts of 253, the longest `since`; the arithmetic is in the comment on `maxListChars` and `tests/panel-logic-test.js` checks the exact figure). Past the ceiling, `listReply` drops tunnels from the end with their `active` and `activeUuids` entries until the reply fits and sets `"truncated": true`; `truncated` is always present. Zero tunnels always fit. `clipIpc` and the 32,768 ceiling stay for plain-text replies (`status`).
**Why.** Codex review of the branch (finding 8): 32 active profiles with legal 256-character names of quotes serialized past 32,768 characters and `clipIpc` cut the JSON, so `list` did not parse.
**Alternative rejected.** Only raising the ceiling: a future field could pass it again and the slice would return. Only dropping entries at 32,768: legal profile sets would lose tunnels that fit easily in a larger reply.

## 2026-12-04 · The helper reads the previous tunnels itself
**Decision.** Exclusive intent is explicit: `wg-helper.sh up --exclusive --max-others N UUID`. Under the lock the helper queries `nmcli -t -f UUID,TYPE connection show --active` and takes every active connection of type `wireguard` but UUID as the previous set. The panel passes no other UUID. Plain `up UUID` (the non-exclusive setting) touches nothing else; `up` with more arguments exits 64. Exit 6: that first query failed, nothing changed. Exit 7: the previous set is larger than N, nothing changed. N is 1 to 31 (65 otherwise): the panel passes the WireGuard profiles of its last list minus the target, at least 1 (a tunnel the list has not caught up with) and at most 31, and its deadline is 95 + 40 N against the helper's worst case of 90 + 40 N. Toasts: 6 "Switch to X not attempted, active tunnels could not be read", 7 "Switch to X not attempted, tunnel list out of date" (the panel refreshes after every action). IPC `on`, `off`, `up` and `down` answer `ok` only when the action started, otherwise `busy`, `already active`, `already connected`, `not active` or `no tunnel`. Since the panel no longer knows the previous set, the toasts for 3, 4, 5 and a deadline name no previous tunnel. This replaces the OTHER arguments of the 2026-12-03 and 2026-12-04 entries; the exit code meanings 0 to 5 stay.
**Why.** Second Codex review of the branch (finding 1): `connectTo` built the OTHERs from the cached list even after a failed discovery and `cmd_up` only looked at those, so a tunnel active outside the snapshot was ignored. `up A` exited 0 with A and B active, or 1 "left disconnected" with B active.
**Alternative rejected.** Passing every known profile as OTHER: a failed first query would then treat all of them as active (2026-12-04 lock entry). Refusing every action while `listFailed`: the helper's own query is the fresher source, and a stale list right after a restore is still wrong without a failure. A fixed deadline for 31 others on every switch: 22 minutes of a stuck panel for a case that needs 32 profiles.

## 2026-12-04 · Toasts name tunnels from the helper's result line
**Decision.** `wg-helper.sh up` prints one line on stdout when it exits 0 to 5: every previous tunnel, space separated, as `+UUID` when the last query of the active connections showed it active and `-UUID` otherwise (also when that query failed); an empty line when there was none. Exits 6, 7, 64, 65, 70 and 75 print nothing, and the restore after a signal writes to `/dev/null`, so the panel's pipe never outlives the helper. The panel parses the line strictly (`parseResult`: at most `maxResultChars` = 1,178 characters, one trailing newline, at most 31 tokens of `+` or `-` and a UUID, single spaces, no duplicate) and builds the toast from it only: 3 "Switch to X failed, back on B", 4 "Switch to X failed, back on B (C not confirmed back)" or "Switch to X failed, C not confirmed back", 5 "X failed and could not be taken down, B not restored". A UUID the last discovery does not know is counted ("B and 1 more", "1 other tunnel"). A missing or malformed line names no tunnel: 3 "previous tunnels back on", 4 "previous tunnels not all confirmed back", 5 without the last clause. A stopped helper (124, 128 and above) says "X timed out, restoring the previous state" or "X was interrupted, restoring the previous state". A success says "Switched to" when the line lists a previous tunnel and "Connected to" when it is empty; only without a line does the panel's own list decide.
**Why.** Second Codex review of the branch (finding 3): the exit 3 toast named the tunnels of the panel's old snapshot, so it said "back on B, C" when the helper had restored only B.
**Alternative rejected.** Naming tunnels only after the next successful discovery: the toast would wait for a poll and say less than the helper already verified. A JSON result: the line is shorter to validate in sh and the panel, and nothing else needs to travel.

## 2026-12-04 · Steps run without the lock and leave nothing behind
**Decision.** Every step `run` starts (`nmcli` calls, the active query) runs as `timeout -k 3 BOUND CMD 9>&-`, and so do the `mkdir` of the lock directory, the `sleep` in `gone` and the `rm` of the EXIT trap: only the helper and the restore it hands over to keep fd 9. When a step ends, done or at its deadline, `reap` sends `kill -KILL -PGID` to the step's process group (the group its `timeout` made), so a child it left behind cannot change a connection once the next step or command runs. There is no wait after that KILL: a process with a KILL pending runs no more code, and the worst-case deadlines stay as they are. The `flock` calls keep fd 9, because they lock it. Short text filters (`grep`, `sed`, `head`) run inline and end before the helper goes on, so they keep it.
**Why.** Second Codex review of the branch (finding 2): fd 9 was inherited by every `timeout`, `nmcli` and descendant, and `run` waited only for `timeout`. A descendant that outlived its step held the lock, and every later `up` and `down` exited 75 with no helper or restore running.
**Alternative rejected.** Closing fd 9 alone: a surviving child could still change a connection after the next command had checked the state. Killing the group alone: a child that leaves the group (`setsid`) would still hold the lock. Waiting up to 1 s with `gone` after every step: up to 2 N + 8 s more in the worst case and a larger panel deadline, for nothing a KILL does not already give.

## 2026-12-04 · Outcomes only from a query that succeeded; listed is not activated
**Decision.** Exits 0 to 5 of `wg-helper.sh up` and 0 and 1 of `down` come only from a query of the active connections that succeeded. Exit 8 means the query that decides failed and nothing is claimed; the result line then marks every previous tunnel `-`. Where that query sits decides what the helper does: after the downs of an exclusive switch it stops before the target goes up and brings the previous tunnels back (the target was never touched, so two gateways cannot result), then exits by the final query (3, 4, 5 or 8); after the target's activation it changes nothing more; after the failed target's down it leaves the previous tunnels down. The query is `nmcli -t -f UUID,TYPE,STATE connection show --active`, which lists a connection from "activating" to "deactivating". "Up" means STATE `activated` (`is_up`): a previous tunnel before the switch, the target for exit 0, a restored tunnel for exit 3, `+UUID` in the result line. "Gone" means not listed in any state (`is_listed` false): every other before the target goes up and for exit 0, the target for exits 1, 3 and 4, every UUID for `down` exit 0. WireGuard connections listed in another state before an exclusive switch are taken down with the previous tunnels and counted against `--max-others`, but never brought back. Panel toasts: `up` 8 "X not confirmed, the tunnel state could not be read", `down` 8 "X not confirmed down, the tunnel state could not be read". This replaces "trusted only when that query fails" (entries "Profiles by UUID, restore from state and through signals" and "Exclusive switch checks the previous tunnels are down first") and "when that query fails, the exit codes of the downs and ups decide" (entry "Exit 5: the failed tunnel is still active"). `list` keeps nmcli's ACTIVE column (yes in every state), so a tunnel in transition shows as active and can still be brought down from the panel.
**Why.** Marketplace reviewer of 1.3.3 (#15658): exit 0 when the final query failed (finding 1), and a deactivating connection counted as restored after a cancelled switch (finding 2). The same pattern was in the check after the downs (a down that returned 0 with the tunnel still up, plus a failed query, brought the target up next to it), in the restore (exit 1 "left disconnected" with the target up) and in `down` (exit 0 "Disconnected" with the tunnel up).
**Alternative rejected.** Reusing 4 for a failed final query: 4 says the target is gone, which nothing verified. Bringing the previous tunnels back when the failed target's state is unknown: two gateways if the target is still up, what exclusive mode exists to prevent. Showing a tunnel in transition as inactive in the panel: it could then not be brought down from the panel or `off`.

## 2026-12-23 · A query answer that is not whole is a failed query
**Decision.** `query_active` reads at most `MAX_QUERY_BYTES` (1 MiB) plus one byte of the active connections. An answer over the limit, or one that cannot be read, leaves `known` and `act` empty and fails like a failed `nmcli`: `up --exclusive` exits 6 before any change, `up` and `down` exit 8 when the final state is unknown, and the restore follows the rules of "Outcomes only from a query that succeeded; listed is not activated". The limit is its own constant, apart from `MAX_LIST_BYTES`, which only shortens the list the panel shows. `list` keeps cutting at 65,536 bytes: a row cut in the middle has no newline and `read` drops it whole, checked at every byte of a row.
**Why.** Codex review of 1.3.4: the answer was cut at 65,536 bytes and taken as complete. The query lists every connection type, so about 1,000 other active connections push a tunnel past the cut, where it read as gone. `up --exclusive` then exited 0 with two tunnels up, and `down` exited 0 with the tunnel still up.
**Alternative rejected.** Keeping 65,536 bytes as the limit of the query: a machine with that many connections could never switch in exclusive mode. No limit at all: every value read from `nmcli` is bounded.
