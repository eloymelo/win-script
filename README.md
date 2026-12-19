# win-script

A small Windows app for setting up a fresh Windows install: pick the apps you want in a window, and it installs them with [winget](https://learn.microsoft.com/windows/package-manager/winget/).

## What it does

- Shows every app from `apps.json`, grouped by category, with a search box.
- Checks which apps are already installed and marks them, so they're skipped.
- Installs the ticked apps one by one, with a progress bar and a log of winget's output. The window stays responsive while it works.
- **Upgrade all** runs `winget upgrade --all` for everything already installed.
- **Save selection** / **Load selection** keep a set of ticked apps in a `.json` file, for example one set for a gaming PC and another for a work laptop.
- **Add app** adds a new winget ID to the list. **Look up** checks the ID with winget and fills in the name; the new app is saved to `apps.json`.

## Run it

1. Download the repository (Code → Download ZIP) and unzip it, or `git clone` it.
2. Right-click `install_app.ps1` and choose **Run with PowerShell**.
3. Accept the admin prompt. winget needs admin rights for most installers.

If Windows blocks the script, open PowerShell in the folder and run:

```powershell
powershell -ExecutionPolicy Bypass -File .\install_app.ps1
```

It needs Windows 10 or 11 with winget (the **App Installer** app from the Microsoft Store, included in Windows 11). Nothing else to install.

## The app list

`apps.json` holds one app per line:

```json
{"category":"Browsers","name":"Firefox","id":"Mozilla.Firefox"}
```

- `id` is the winget ID. Find one with `winget search <name>`, or on [winget.run](https://winget.run). Microsoft Store apps use their Store ID, such as `9NKSQGP7F2NH` for WhatsApp.
- `category` decides the group in the window. A new category name makes a new group.
- `args` is optional: extra winget arguments for that app. Battle.net uses it to set its install folder:

```json
{"category":"Gaming","name":"Battle.net","id":"Blizzard.BattleNet","args":["--location","C:\\Program Files (x86)\\Battle.net"]}
```

You can edit the file by hand or use **Add app** in the window.
