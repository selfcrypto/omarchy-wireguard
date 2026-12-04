# Status

Current state only. The next session starts here. History: `docs/history/status-journal.md`.
Budget 15 KB.

## Where things stand, 2026-12-04

| Thing | State |
|---|---|
| Released | 1.3.0 (`a7e1b5e`), verified on the marketplace (#12623, approved 2026-10-26) |
| In review | 1.3.2 (tag `v1.3.2`), `[Verify]` #15658 open since 2026-11-22 and retargeted from 1.3.1 on 2026-12-03, after a reviewer found that a failed exclusive switch left the previous tunnel down |
| `main` on GitHub | 1.3.2, tag `v1.3.2` |
| Branch `fix/uuid-and-interrupted-switch` | Profiles by UUID, a restore that survives a deadline or a signal, the previous tunnels read by the helper under its lock; answer to the second review of #15658; not pushed, no version bump |
| Installed copy | 1.3.0 plus the 1.3.1 working files (`AccentSwitch.qml`, `Panel.qml`) copied in; `omarchy plugin update` after approval |

## Pending

- Branch `fix/uuid-and-interrupted-switch`: every finding of both Codex reviews is fixed. Next the helper live check (`docs/runbooks/testing.md`: `up --exclusive`, a failed switch with a throwaway `ifname lo` profile), then the live check in the shell (two profiles with one name, a failed switch, IPC `up` with a shared name, a second action while a restore runs, a switch with the panel open shows "checking…" and then the new exit IP), version, tag and retarget #15658 (decision "Profiles by UUID, restore from state and through signals").
- Approval of `[Verify]` #15658, then `omarchy plugin update io.github.selfcrypto.wireguard`. Push nothing without asking.

## Done

- **2026-12-04.** Second Codex review of the branch: exclusive `up --exclusive --max-others N UUID` reads the previous tunnels itself under the lock, exit 6 (query failed) and 7 (more than N) change nothing, IPC `on`, `off`, `up`, `down` answer what happened (decision "The helper reads the previous tunnels itself"); `up` prints a result line and toasts name only verified tunnels (decision "Toasts name tunnels from the helper's result line"); steps run without fd 9 and their group is killed when they end (decision "Steps run without the lock and leave nothing behind"). Helper test 59 cases (bash and dash), panel test 19.
- **2026-12-04.** Codex review of the branch, round 2c: an exit-IP lookup or traffic sample is dropped when the active tunnel changed after it started, and a fresh lookup starts for the new one (decision "Exit IP and traffic samples belong to one connection"); IPC `list` is whole JSON up to the worst case of the limits, and past its ceiling drops tunnels with `"truncated": true` (decision "IPC list is never cut through"). Panel logic test `tests/panel-logic-test.js`, 11 cases.
- **2026-12-04.** Codex review of the branch, round 2b: an interrupted step dies with its whole process group, also under dash, and BusyBox ash is refused with exit 70 (decision "An interrupted step dies with its whole group; bash or dash only"); one `flock` for `up`, `down` and the restore, which keeps it after the outer KILL, exit 75 and its toast when it is taken, deadline toast for a KILLed `timeout` (decision "One lock for every command that changes connections"); one scratch file next to the lock, removed by the restore (decision "One scratch file next to the lock"). Helper test 42 cases, passing under bash and dash.
- **2026-12-04.** Codex review of the branch, round 2a: exclusive switch verifies every previous tunnel is down before the target goes up (decision "Exclusive switch checks the previous tunnels are down first"); the restore checks the failed tunnel is down, exit 5 and a toast when it is not (decision "Exit 5: the failed tunnel is still active"); a failed discovery exits 1 and the panel keeps its last tunnels as "Status unavailable" (decision "Failed discovery keeps the last snapshot"); interface names are JSON-escaped (decision "Interface names are JSON-escaped"). Helper test 35 cases.
- **2026-12-04.** On the branch: helper and panel address profiles by UUID, IPC refuses unknown and shared names, restore set and exit codes come from the active connections nmcli reports, TERM/INT/HUP mid-switch restores in a process group the outer KILL does not reach. Helper test 23 cases (fake nmcli with state).
- **2026-12-03.** Live check of the fix with a profile that cannot activate: failed switch back on the previous tunnel, plain failure left disconnected, toasts correct. Codex review (Sol, medium): the toast for a partial restore of several tunnels no longer claims a full disconnection.

- **2026-12-03.** Failed exclusive switch restores the tunnels it took down (helper exit 3 or 4,
  toast names them); first helper test, `tests/wg-helper-test.sh`. On the branch only.
- **2026-11-22.** 1.3.1: the connect switch has an accent track when on, own component `AccentSwitch.qml`
  (same file as Power Saving's); `preview.png` shows it (switch redrawn in place).
- **2026-10-22.** 1.3.0: live card with traffic graph and exit IP tag, grouped tunnel rows with
  key caps, theme accent, new preview, em dashes removed, repo-docs layout.
- **2026-10-22.** Marketplace rejected the first push: `AGENTS.md` was a symlink. Now a file.
