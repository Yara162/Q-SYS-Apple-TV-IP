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
3. Set **IP address** or **Device name**:
   - **IP address** (recommended, with a DHCP reservation): the plugin connects to the Apple TV at that address and shows the name it reports in Device name.
   - **Device name**, with IP address blank: the Apple TV's name as shown in Settings > General > About > Name (for example "Living room Apple TV"; capitals don't matter). The plugin finds it on the network by that name.
4. Deploy the design.

## Pairing

Pairing is done once per Apple TV and takes about 15 seconds.

1. Press **Pair**. The Apple TV shows a 4-digit PIN.
2. Type the PIN into the **PIN** field. Status shows "Pairing… working".
3. When pairing finishes, Status shows **Connected** and the Credentials field fills in. On the Apple TV the plugin is listed as **The Q-SYS IP Plugin** under Settings > Remotes and Devices.

With the **Now Playing** property on, pairing has two steps, each with its own PIN:

1. Press **Pair**. Status shows "Pairing… enter PIN 1 of 2". Type the PIN the TV shows (this pairs the remote).
2. After about 15 seconds the TV shows a second PIN and Status shows "Pairing… enter PIN 2 of 2". Type it (this pairs AirPlay, which carries what is playing).
3. Status shows **Connected**; the AirPlay creds field fills in and the Now Playing LED lights.

If the second step fails, the remote still pairs and connects; the Now Playing page reads "Pair to enable Now Playing". Press Pair again to redo both steps.

If you already paired a computer with pyatv (`atvremote --protocol companion pair`), you can paste its credential string into **Credentials** instead.

The credentials are saved in the plugin and in `media/AppleTV-IP/` on the Core. After you redeploy the design from Designer, the plugin reads them back from that folder. **Unpair** forgets them; the Apple TV also lists the pairing under Settings > Remotes and Devices, where it can be removed.

## Pages

- **Setup:** Status, Device name, IP address, Pair, PIN, Unpair, Credentials.
- **Remote:** d-pad and OK, Menu, Home, Play/Pause, Previous, Next, Volume + and −, skip back and forward 10 s, rewind and fast-forward (hold), and LEDs showing which of these the playing app allows right now. Holding a key works like the Apple TV remote. Volume works only when the Apple TV controls the TV's or receiver's volume (Settings > Remotes and Devices > Volume Control, over HDMI-CEC or IR); the Vol LED shows whether it does. Over CEC or IR the Apple TV can only step the volume up and down, so there is no volume level fader.
- **Now Playing** (with the **Now Playing** property on): the app, title, artist, album, genre, play state, position and duration with a seek bar (drag it to seek, where the app allows it), repeat and shuffle, and Previous, Play/Pause, Next, Repeat and Shuffle buttons. Status at the bottom shows the AirPlay connection. Apps that share little (Netflix sends only a play state) leave the other fields blank. The position is worked out from the Apple TV's timestamps, so the Core's clock should be set (NTP).
- **Keyboard:** types into the text field that is open on the Apple TV (a YouTube search, a sign-in box). Use the on-screen keys (Shift for capitals), or type a whole entry into **Type & Enter** and press Enter to replace the field's text. The **Text field** LED lights while the Apple TV is waiting for text, and the box beside it shows what is in the field. With no text field open, the keys do nothing.
- **Apps:** one row per app button. The **App Buttons** property (0–50, default 8) sets how many; 0 removes the page. Each row's app name is also on an output pin (App01Name and so on) for labelling UCI buttons.
- **About:** version, licence and credits.

## App buttons

- When the plugin connects, it reads the list of apps installed on the Apple TV. Each row's dropdown lists them; the button next to it opens the chosen app, and its legend shows the app's name. The **Name** output carries the same name for a UCI.
- Rows nobody has set are pre-filled from the installed apps: TV, YouTube, Netflix, Plex, Disney+, Prime Video, HBO Max, Hulu, Paramount+, Peacock, Music and Spotify first (where installed), then the rest in the Apple TV's order.
- Choose **-** to keep a row empty; pre-filling leaves it empty.
- The choices are saved in `media/AppleTV-IP/` next to the credentials, so they survive a redeploy. **Refresh Apps** reads the list again after installing or removing apps.
- The Apple TV's protocol gives names only, no icons; put icons on the UCI buttons as you like.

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
| Pairing… enter PIN 1 of 2 / PIN 2 of 2 | Two-step pairing with Now Playing on (see Pairing). |
| Apple TV not found (Not present) | Check Device name or IP address, and that the Apple TV is on and on the same network. The plugin keeps looking. |

The Now Playing page has its own status line: **Connected**, **Connecting…**, **Pair to enable Now Playing**, **Pair required** (AirPlay pairing was removed on the TV: press Pair), or **Lost, retrying in N s** (it reconnects on its own; the remote keeps working meanwhile).

Set the **Debug Output** property to On to see what the plugin is doing in the debug window.
