# Apple TV IP Control plugin: setup

Commissioning steps for each Apple TV the plugin controls. Do these before pairing the plugin.

## Apple TV settings

| Setting | Value | Why |
| --- | --- | --- |
| Settings > General > Sleep After | **Never** | The plugin controls the Apple TV over the network. Waking an Apple TV from deep sleep over IP is unreliable, so keeping it awake means the plugin never has to. |

The plugin has no Sleep button for this reason. If someone puts the Apple TV to sleep with its own remote, the plugin's Wake button may not be able to wake it. In that case, wake it with the Apple TV remote.

## Network

- Put the Apple TV and the Q-SYS Core on the same subnet. The plugin finds the Apple TV with mDNS (Bonjour), which does not cross routers.
- Give the Apple TV a DHCP reservation, so the address stays the same if you use the plugin's manual IP mode.

## Pairing

Pairing steps will be added when pairing is built (phase 3 of `docs/BUILD_PLAN.md`).
