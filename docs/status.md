# Status

Current state only. The next session starts here. History: `docs/history/status-journal.md`.
Budget 15 KB.

## Where things stand, 2026-12-23

| Thing | State |
|---|---|
| Released | 1.3.0 (`a7e1b5e`), verified on the marketplace (#12623, approved 2026-10-26) |
| In review | 1.3.3 (tag `v1.3.3`), `[Verify]` #15658 open since 2026-11-22, retargeted on 2026-12-04 after the reviewer's second round on 1.3.2 (an interrupted switch, connection changes by display name) |
| `main` on GitHub | 1.3.3, tag `v1.3.3` |
| Branch `fix/verify-final-state` | 1.3.4, local only: the reviewer's round on 1.3.3 (exit 0 with a failed final query, a deactivating tunnel counted as restored) and the Codex review of the branch (a cut query answer trusted as complete). Not pushed, not tagged, `[Verify]` #15658 still names 1.3.3 |
| Checked live | Helper level with real NetworkManager on 2026-12-04: `list`, plain `up`, `up --exclusive` both ways, a failed switch with a throwaway `ifname lo` profile (exit 3, previous tunnel back), exit 7 with more tunnels than expected, `down`, exit 1 with nothing before. Not checked in the shell: the screen was locked during the release |
| Installed copy | 1.3.0 plus the 1.3.1 working files (`AccentSwitch.qml`, `Panel.qml`) copied in; `omarchy plugin update` after approval |

## Pending

- 1.3.4: Kike's go-ahead to merge `fix/verify-final-state`, push, tag `v1.3.4` and move `[Verify]` #15658 to its SHA (`docs/runbooks/release.md`). The Codex Sol medium review of the branch is done (2026-12-23, one Medium finding, fixed).
- Live check of 1.3.4 at helper level with real NetworkManager: STATE values in `connection show --active` during a switch (checked read-only on 2026-12-04, nmcli 1.58.1, `activated` for up connections).
- Live check in the shell for 1.3.3 (`docs/runbooks/testing.md`): two profiles with one name, a failed switch, IPC `up` with a shared name, a second action while a restore runs, a switch with the panel open.
- Approval of `[Verify]` #15658, then `omarchy plugin update io.github.selfcrypto.wireguard`. Push nothing without asking.

## Done

- **2026-12-23.** Codex review of 1.3.4, its one finding reproduced and fixed: `query_active` cut the active connections at 65,536 bytes and took the rest as gone, so exclusive `up` and `down` could exit 0 with another tunnel activated. An answer over `MAX_QUERY_BYTES` (1 MiB) or one that cannot be read is now a failed query, exit 6 or 8 (decision "A query answer that is not whole is a failed query"). Helper test 80 cases (bash and dash, 10 of the 11 new ones fail on 5616ca2), panel test 20.
- **2026-12-04.** Reviewer round on 1.3.3, both findings reproduced on 97549f6 and fixed on `fix/verify-final-state` (1.3.4): exits 0 to 5 of `up` and 0 and 1 of `down` come only from a query that succeeded, exit 8 and its toasts when the deciding query fails; "up" means STATE `activated`, "gone" means not listed in any state (decision "Outcomes only from a query that succeeded; listed is not activated"). Same pattern fixed in the check after the downs, the restore and `down`. Helper test 69 cases (bash and dash, 13 fail on 97549f6), panel test 20.
- **2026-12-04.** Second Codex review of the branch: exclusive `up --exclusive --max-others N UUID` reads the previous tunnels itself under the lock, exit 6 (query failed) and 7 (more than N) change nothing, IPC `on`, `off`, `up`, `down` answer what happened (decision "The helper reads the previous tunnels itself"); `up` prints a result line and toasts name only verified tunnels (decision "Toasts name tunnels from the helper's result line"); steps run without fd 9 and their group is killed when they end (decision "Steps run without the lock and leave nothing behind"). Helper test 59 cases (bash and dash), panel test 19.
- **2026-12-04.** Codex review of the branch, round 2c: an exit-IP lookup or traffic sample is dropped when the active tunnel changed after it started, and a fresh lookup starts for the new one (decision "Exit IP and traffic samples belong to one connection"); IPC `list` is whole JSON up to the worst case of the limits, and past its ceiling drops tunnels with `"truncated": true` (decision "IPC list is never cut through"). Panel logic test `tests/panel-logic-test.js`, 11 cases.
- **2026-12-04.** Codex review of the branch, round 2b: an interrupted step dies with its whole process group, also under dash, and BusyBox ash is refused with exit 70 (decision "An interrupted step dies with its whole group; bash or dash only"); one `flock` for `up`, `down` and the restore, which keeps it after the outer KILL, exit 75 and its toast when it is taken, deadline toast for a KILLed `timeout` (decision "One lock for every command that changes connections"); one scratch file next to the lock, removed by the restore (decision "One scratch file next to the lock"). Helper test 42 cases, passing under bash and dash.
- **2026-12-04.** Codex review of the branch, round 2a: exclusive switch verifies every previous tunnel is down before the target goes up (decision "Exclusive switch checks the previous tunnels are down first"); the restore checks the failed tunnel is down, exit 5 and a toast when it is not (decision "Exit 5: the failed tunnel is still active"); a failed discovery exits 1 and the panel keeps its last tunnels as "Status unavailable" (decision "Failed discovery keeps the last snapshot"); interface names are JSON-escaped (decision "Interface names are JSON-escaped"). Helper test 35 cases.
- **2026-12-04.** On the branch: helper and panel address profiles by UUID, IPC refuses unknown and shared names, restore set and exit codes come from the active connections nmcli reports, TERM/INT/HUP mid-switch restores in a process group the outer KILL does not reach. Helper test 23 cases (fake nmcli with state).
