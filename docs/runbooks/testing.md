# Testing

Static checks and the helper test (the lint warnings about unqualified access and `QObject`
members are the baseline, 60 on 2026-12-04). `tests/wg-helper-test.sh` runs `wg-helper.sh up`,
`down` and `list` against a fake `nmcli` that logs its calls and keeps the active set in a file,
so it never touches the network (80 cases on 2026-12-23; `node tests/panel-logic-test.js` 20). It takes about 20 s (five cases send signals mid-switch). `WG_HELPER=<path>` runs the same cases against another helper, for example a released one, to show a new case fails there.
`tests/panel-logic-test.js` cuts the named functions and `readonly property` bindings out of
`Panel.qml` and runs them under node (no npm packages) with stubs of Quickshell's `Process`; a
renamed function makes it fail, so rename it in the test too:

```bash
sh -n wg-helper.sh
sh tests/wg-helper-test.sh
node tests/panel-logic-test.js
/usr/lib/qt6/bin/qmllint -I ~/.local/share/qml-imports -I /usr/lib/qt6/qml Panel.qml
```

The helper must also pass under dash (finding 5 of the 2026-12-04 Codex review was dash only).
dash is not installed: take the signed Arch package from the Omarchy mirror (current file name:
`pacman -Sp dash`), verify it, extract
only the binary and put an `sh` link to it first on `PATH`. Stop if the signature check fails.

```bash
T=$(mktemp -d) && cd "$T"
curl -fsSLO https://stable-mirror.omarchy.org/core/os/x86_64/dash-0.5.13.5-1-x86_64.pkg.tar.zst
curl -fsSLO https://stable-mirror.omarchy.org/core/os/x86_64/dash-0.5.13.5-1-x86_64.pkg.tar.zst.sig
pacman-key --verify dash-0.5.13.5-1-x86_64.pkg.tar.zst.sig dash-0.5.13.5-1-x86_64.pkg.tar.zst
mkdir root dash-path && tar -xf dash-0.5.13.5-1-x86_64.pkg.tar.zst -C root usr/bin/dash
ln -s "$T/root/usr/bin/dash" dash-path/sh
cd - && PATH="$T/dash-path:$PATH" sh tests/wg-helper-test.sh
```

Type check of the panel test (node types in a scratch directory, nothing global). Must print
nothing; `jsconfig.json` leaves `checkJs` off because the test is untyped on purpose:

```bash
T=$(mktemp -d)
npm install --cache "$T/npm-cache" --prefix "$T" --no-audit --no-fund --ignore-scripts @types/node
tsc --allowJs --checkJs --noEmit --target es2022 --module commonjs --types node \
  --typeRoots "$T/node_modules/@types" --strict false tests/panel-logic-test.js
```

BusyBox ash is not supported (the helper exits 70 under it); see `docs/decisions.md`.

Live check of the helper alone, with real `nmcli` (ask first: it brings tunnels up and down).
`A` and `B` are UUIDs from `list`; the throwaway profile cannot activate (no peer, `ifname lo`
is taken by the loopback) and is deleted at the end:

```bash
sh wg-helper.sh list
sh wg-helper.sh up "$B"; echo "exit $?"                            # B up, no result for plain up
sh wg-helper.sh up --exclusive --max-others 1 "$A"; echo "exit $?" # prints -B, exit 0, only A active
nmcli -t -f UUID,TYPE connection show --active
sh wg-helper.sh up --exclusive --max-others 1 "$B"; echo "exit $?" # -A, exit 0
nmcli connection add type wireguard con-name wg-throwaway ifname lo autoconnect no
X=$(nmcli -g connection.uuid connection show wg-throwaway)
sh wg-helper.sh up --exclusive --max-others 1 "$X"; echo "exit $?" # +B, exit 3, B active again
sh wg-helper.sh up "$A"; echo "exit $?"                            # plain up: A and B active
sh wg-helper.sh up --exclusive --max-others 1 "$X"; echo "exit $?" # no output, exit 7, A and B untouched
sh wg-helper.sh down "$A" "$B"; echo "exit $?"
nmcli connection delete wg-throwaway
```

Live check in the shell. Copy the panel into the installed clone, restart the shell, open it:

```bash
P=~/.config/omarchy/plugins/io.github.selfcrypto.wireguard
cp Panel.qml wg-helper.sh "$P"/
omarchy restart shell
omarchy-shell io.github.selfcrypto.wireguard open
omarchy-shell io.github.selfcrypto.wireguard list
journalctl --user --since "-2 min" | grep -i wireguard
```

Connecting a tunnel changes the machine's routing: ask first. For screenshots of the connected
state, feed sample data instead (a temporary `Timer` in the installed copy that sets `tunnels`,
`publicIp` and the rate histories, as done for `preview.png` on 2026-10-22), then copy the real
`Panel.qml` back.

Put the installed copy back to the released version:

```bash
git -C "$P" checkout -- . && git -C "$P" clean -fd && omarchy restart shell
```
