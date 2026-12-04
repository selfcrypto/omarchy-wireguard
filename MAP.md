# omarchy-wireguard: where each thing is

Paths are relative to this file. Every symbol with its line number: `SYMBOLS.md` (generated,
grep it). This file says what each file is for and where to go for a kind of change.

## I want to change…

| What | Where | Also moves |
|---|---|---|
| How tunnels are found | `wg-helper.sh` (`list`), `Panel.qml` (`statusProc`, `refresh`) | README "How it runs things" |
| Connecting, switching, disconnecting | `Panel.qml` (`connectTo`, `disconnectFrom`, `disconnectAll`), `wg-helper.sh` (`cmd_up`, `cmd_down`, `restore`, `interrupted`, `gone`, `take_lock`) | `tests/wg-helper-test.sh`, deadlines in both files |
| Profile identity (UUID), name lookup for IPC | `Panel.qml` (`tunnelByUuid`, `resolveTunnel`, `defaultUuid`), `wg-helper.sh` (`valid_uuid`) | README "IPC" |
| The default tunnel | `Panel.qml` (`defaultUuid`, `defaultName`, `setDefault`) | README "Configuration" |
| Traffic rates and the graph | `Panel.qml` (`sampleTraffic`, `takeTraffic`, `trafficProc`, `rxHistory`, `TrafficGraph`), `wg-helper.sh` (`stats`) | `tests/panel-logic-test.js` |
| The exit IP check | `Panel.qml` (`checkIp`, `takeIp`, `ipEnded`, `ipProc`, `ipVerified`, `ipMismatch`), `wg-helper.sh` (`ip`) | README "Requirements and dependencies", `tests/panel-logic-test.js` |
| Which connection a sample or lookup belongs to | `Panel.qml` (`connGen`, `connectionChanged`, `isCurrent`) | `tests/panel-logic-test.js` |
| Toasts | `Panel.qml` (`notifyOutcome`), `wg-helper.sh` (`notify`, `notify-connect`) | |
| The panel layout, key caps, footer | `Panel.qml` (`KeyCap`, the `column` under `KeyboardPanel`) | `preview.png` |
| A panel key | `Panel.qml` (`keyCatcher` `onTextKey`) | README "Usage", footer |
| An IPC call | `Panel.qml` (`IpcHandler`; `list` in `tunnelsJson`, `listReply`) | README "IPC", `tests/panel-logic-test.js` |
| Limits on names, hosts, replies | `Panel.qml` (`max*` properties), `wg-helper.sh` | worst case in the `maxListChars` comment and its test |
| Marketplace text or version | `manifest.json` | `docs/runbooks/release.md` |

## Files

| File | Role |
|---|---|
| `Panel.qml` | The widget: state from NetworkManager, panel, traffic graph, exit IP, toasts, IPC |
| `AccentSwitch.qml` | On/off switch of the hero: stock size, accent track when on |
| `wg-helper.sh` | One supervised process per operation; validates and clips everything it prints |
| `tests/wg-helper-test.sh` | `wg-helper.sh up`, `down`, `list` against a fake `nmcli` with state: exit codes, nmcli calls, final active set, signals mid-switch, the lock; passes under bash and dash |
| `tests/panel-logic-test.js` | Real `Panel.qml` functions and bindings under node with Quickshell `Process` stubs: exit IP and traffic samples per connection, IPC `list` size; fails when a named function is missing |
| `manifest.json` | Plugin id, version, settings schema, marketplace descriptions |
| `preview.png` | Marketplace image, 1920×960, from a screenshot of the panel with sample data |
