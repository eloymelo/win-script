# win-script

A small Windows app for setting up a fresh Windows install: pick the apps you want in a window, and it installs them with [winget](https://learn.microsoft.com/windows/package-manager/winget/).

## What it does

- Shows every app from `apps.json`, grouped by category, with a search box.
- Checks which apps are already installed and marks them, so they're skipped.
- Installs the ticked apps one by one, with a progress bar and a log of winget's output. The window stays responsive while it works.
- **Upgrade all** runs `winget upgrade --all` for everything already installed.
- **Save selection** / **Load selection** keep a set of ticked apps in a `.json` file, for example one set for a gaming PC and another for a work laptop.
- **Add app** adds new software to the list. Search winget by name, click a result, and it fills in the ID and name and suggests a category. You can also type an ID and click **Look up**. The new app is saved to `apps.json`.

### How the category is suggested

The suggestion comes from the package's winget tags, name, publisher and description, matched against keyword lists for each category (`$categoryHints` near the Add app code in `install_app.ps1`). Tags count most, the description least. The best match fills the Category box; you can pick another or type a new one before adding. If nothing matches, the box stays empty. To improve the suggestions, add keywords to those lists.

## Run it

It needs Windows 10 or 11 with winget (the **App Installer** app from the Microsoft Store, included in Windows 11). Nothing else to install.

### From the web, in one line

Open PowerShell and run:

```powershell
irm https://raw.githubusercontent.com/eloymelo/win-script/main/install_app.ps1 | iex
```

It downloads `install_app.ps1` and `apps.json` to `%LOCALAPPDATA%\win-script`, asks for admin rights and opens the window. Those files are downloaded fresh on every run, so apps added with **Add app** there don't last: the log shows the line to add to `apps.json` in the repo. Saved selections go to your Documents folder.

### From a local copy

1. Download the repository (Code → Download ZIP) and unzip it, or `git clone` it.
2. Right-click `install_app.ps1` and choose **Run with PowerShell**.
3. Accept the admin prompt. winget needs admin rights for most installers.

If Windows blocks the script, open PowerShell in the folder and run:

```powershell
powershell -ExecutionPolicy Bypass -File .\install_app.ps1
```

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
