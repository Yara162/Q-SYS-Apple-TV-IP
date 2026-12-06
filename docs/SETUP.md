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

## Adding the plugin

1. Copy `AppleTV-IP.qplug` to your Q-SYS plugins folder (`Documents\QSC\Q-Sys Designer\Plugins`), then restart Designer.
2. Drag **Apple TV IP** (folder "Smart Spaces WI") from Schematic Elements into the design. Use one plugin per Apple TV.
3. Set either **Device name** or **IP address**:
   - **Device name:** the Apple TV's name as shown in Settings > General > About > Name (for example "Living Room Apple TV"). The plugin finds it on the network by that name.
   - **IP address:** use this if you prefer, or if discovery does not work across your network. Leave Device name blank.
4. Deploy the design.

## Pairing

Pairing is done once per Apple TV and takes about 15 seconds.

1. Press **Pair**. The Apple TV shows a 4-digit PIN.
2. Type the PIN into the **PIN** field. Status shows "Pairing… working".
3. When pairing finishes, Status shows **Connected** and the Credentials field fills in. On the Apple TV the plugin is listed as **The Q-SYS IP Plugin** under Settings > Remotes and Devices.

If you already paired a computer with pyatv (`atvremote --protocol companion pair`), you can paste its credential string into **Credentials** instead.

The credentials are saved in the plugin and in `media/AppleTV-IP/` on the Core. After you redeploy the design from Designer, the plugin reads them back from that folder. **Unpair** forgets them; the Apple TV also lists the pairing under Settings > Remotes and Devices, where it can be removed.

## Status

| Status | Meaning |
| --- | --- |
| Connected (OK) | Ready; the remote keys work. |
| Discovering… / Connecting… (Initializing) | Finding or connecting to the Apple TV. Connecting takes about half a second. |
| Not paired (Compromised) | Press Pair. |
| Pair required (Compromised) | The Apple TV no longer accepts these credentials (unpaired on the TV, or a different Apple TV). Press Pair. |
| Credentials invalid (Compromised) | The Credentials field does not hold a valid credential string. |
| Wrong PIN (Fault) | Press Pair and try again. |
| Connection lost, retrying in N s (Fault) | The plugin reconnects automatically: 2, 4, 8, then every 30 seconds. |
| Apple TV not found (Not present) | Check Device name or IP address, and that the Apple TV is on and on the same network. The plugin keeps looking. |

Set the **Debug Output** property to On to see what the plugin is doing in the debug window.
