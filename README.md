<p align="center"><img src="docs/banner.svg" width="640" alt="Animated illustration of Claude, Codex and Grok limit bars running down and refilling"></p>

<h1 align="center">AI Usage</h1>

<p align="center">See how much of each AI subscription you have left, right in your Mac's menu bar.</p>

## What it does

- **Tracks Claude, Codex and Grok:** session and weekly limits, refreshed every 5 minutes.
- **Shows what's left, not what's used:** a full bar means plenty left, an almost empty one means you're nearly out.
- **Menu bar app:** one bar per AI in its own colour. Click for every limit window and its reset countdown.
- **Widgets:** a Notification Center widget for Mac, and an iPhone widget through Scriptable.
- **Burn rate:** warns you when you're on pace to run out before the limit resets.
- **Add your own:** any other AI can be tracked with a small JSON file.

## Install

Needs macOS 14 or later, Python 3, and the Xcode command line tools (`xcode-select --install`). The Notification Center widget also needs full Xcode; without it the installer skips the widget.

```bash
git clone https://github.com/YaBoiZo/AIUsage.git
cd AIUsage
./install.sh
```

Keep the folder after installing, since the background collector runs from it. You also need to be signed in to the tools you want tracked (`claude auth login`, `grok login`, or the Codex app).

## Privacy

It uses the sign-ins already on your Mac to ask each provider for your usage. The numbers are saved on your Mac and copied to your own iCloud Drive (that is how the iPhone widget reads them). Nothing goes to me.

## Uninstall

```bash
launchctl bootout gui/$UID/local.aiusage.menubar
launchctl bootout gui/$UID/local.aiusage.collector
rm ~/Library/LaunchAgents/local.aiusage.*.plist
```

Then delete `AI Usage Menu.app` and `AI Usage.app` from `/Applications`, and the `~/.aiusage` folder.

## More

[How it works](docs/HOW-IT-WORKS.md): where each number comes from, iPhone setup, adding another AI, alerts and troubleshooting.

## License

[MIT](LICENSE)
