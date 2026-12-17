# Dock Brightness

A macOS menu bar app that changes the real (hardware) brightness and contrast of a monitor connected through a **Dell WD19TB** dock, where MonitorControl, BetterDisplay and m1ddc may get no response.

## Does this apply to you?

- You have an Apple Silicon Mac.
- Your monitor is connected to the DisplayPort output of a dock that contains a Synaptics MST hub.
- The picture is fine, but brightness apps report that the display does not support DDC.

If those apps already work for you, you don't need this one.

## Tested setup

| Mac | macOS | Dock | Monitor |
|---|---|---|---|
| MacBook Pro 16" (M1 Pro) | 26.6.2 | Dell WD19TB, firmware 60.60 | Samsung Odyssey G7 (LC32G7xT), DisplayPort |

This is the only setup tested so far. Other docks with a Synaptics hub may work. Please [open an issue](../../issues) with your result either way.

## Install

You need Apple's command line tools. If you don't have them:

```bash
xcode-select --install
```

Then build the app and copy it to Applications:

```bash
git clone https://github.com/cinesquad/dock-brightness.git
cd dock-brightness
./build.sh
cp -R "Dock Brightness.app" /Applications/
open "/Applications/Dock Brightness.app"
```

On first launch the app adds itself to your login items. You can turn that off in its menu.

## Use

Click the sun icon in the menu bar for the **Brightness** and **Contrast** sliders.

| Shortcut | Action |
|---|---|
| `⌃⌥⌘↑` | Brightness up 5% |
| `⌃⌥⌘↓` | Brightness down 5% |

To use your keyboard's own brightness keys, choose **Use Keyboard Brightness Keys** from the menu. macOS will ask for the Accessibility permission, which the app needs to receive those keys.

From a terminal:

```bash
"/Applications/Dock Brightness.app/Contents/MacOS/DockBrightness" --get
"/Applications/Dock Brightness.app/Contents/MacOS/DockBrightness" --set 40
```

## How it works

Monitors accept brightness commands over DDC/CI, which is I2C at address `0x37`, carried over the DisplayPort AUX channel. On the tested dock, a plain I2C request for that address fails at the hub, so the usual apps cannot reach the monitor.

The DisplayPort standard has "sideband" messages that name the hub port a request is for. This app wraps each DDC command in one of those messages and writes it to the hub's mailbox (DPCD `0x1000`). The reply is read from `0x1400`.

Three findings from the WD19TB, in case you are building something similar:

1. **`REMOTE_I2C_WRITE` had no effect.** The hub acknowledged it, but the monitor's value did not change. Sending the same bytes in the write phase of a `REMOTE_I2C_READ` works.
2. **The order of the reply steps matters.** Read the whole reply first, then acknowledge once at DPCD `0x201`. Acknowledging without reading caused up to about 1,000 interrupts and stalled the link for seconds.
3. **The hub reports no MST support** in DPCD `0x021` on this Mac, yet it still answers sideband messages. The app therefore recognises the hub by its Synaptics ID (`90-CC-24`).

The protocol code is in [`ddc.m`](ddc.m) and the interface is in [`main.swift`](main.swift).

## Limitations

- It uses private macOS functions (`IODPDevice…`), so a macOS update could break it.
- It controls one monitor: the first one that answers behind the hub.
- Dragging a slider moves the brightness in small jumps, because each command occupies the link for roughly half a second to a second.
- Keyboard shortcuts, waking from sleep and replugging the dock have not been tested thoroughly.
- Volume is not supported. The tested monitor does not accept volume commands.

## Troubleshooting

**The menu says "Monitor not found".** Check that DDC/CI is turned on in the monitor's own menu, if it has that setting, and that the monitor is showing the Mac's picture. Then open the menu again.

**The brightness keys stopped working after a rebuild.** macOS ties the Accessibility permission to the exact build. Remove the app from System Settings > Privacy & Security > Accessibility and add it again.

## Privacy

The app makes no network connections and collects no data.

## Uninstall

Turn off **Start at Login** in the menu, quit the app, and delete it from Applications.

## Credits

The idea of reaching the monitor with sideband messages came from [DockDDC](https://github.com/sanjeevmax6/dockddc) by sanjeevmax6. If your dock's hub reports MST support, try that app too. The code here was written with the help of Claude.

Not affiliated with Dell, Samsung, Synaptics or Apple.

## License

[MIT](LICENSE)
