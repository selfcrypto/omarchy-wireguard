# Status

Current state only. The next session starts here. History: `docs/history/status-journal.md`.
Budget 15 KB.

## Where things stand, 2026-12-03

| Thing | State |
|---|---|
| Released | 1.3.0 (`a7e1b5e`), verified on the marketplace (#12623, approved 2026-10-26) |
| In review | 1.3.1 (`47e66a9`), `[Verify]` #15658 open since 2026-11-22. A reviewer found that a failed exclusive switch leaves the previous tunnel down |
| Fix | Branch `fix/restore-on-failed-switch`, not pushed: a failed switch brings the previous tunnels back (decision "Failed switch restores the previous tunnels"), `tests/wg-helper-test.sh` |
| `main` on GitHub | 1.3.1, tag `v1.3.1` |
| Installed copy | 1.3.0 plus the 1.3.1 working files (`AccentSwitch.qml`, `Panel.qml`) copied in; `omarchy plugin update` after approval |

## Pending

- Live check of the fix in the shell (`docs/runbooks/testing.md`), with Kike's permission: it changes routing.
- Version bump to 1.3.2 in `manifest.json`, merge, tag, push.
- Retarget `[Verify]` #15658 to the 1.3.2 commit and reply to the reviewer.

## Done

- **2026-12-03.** Failed exclusive switch restores the tunnels it took down (helper exit 3 or 4,
  toast names them); first helper test, `tests/wg-helper-test.sh`. On the branch only.
- **2026-11-22.** 1.3.1: the connect switch has an accent track when on, own component `AccentSwitch.qml`
  (same file as Power Saving's); `preview.png` shows it (switch redrawn in place).
- **2026-10-22.** 1.3.0: live card with traffic graph and exit IP tag, grouped tunnel rows with
  key caps, theme accent, new preview, em dashes removed, repo-docs layout.
- **2026-10-22.** Marketplace rejected the first push: `AGENTS.md` was a symlink. Now a file.
