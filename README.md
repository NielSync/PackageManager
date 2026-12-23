# Package Manager

One window to list, update and uninstall coding tools that were installed by different package managers on Windows.

The window shows one list with all tools. You can select a tool and press **Update Selected** or **Uninstall Selected**. The window asks you to confirm before it uninstalls a tool.

## Supported managers

npm, bun, irx, pnpm, pipx, uv, cargo, gem, dotnet, winget, scoop, and the npx cache (read-only).

## Start the tool

1. Download `PackageManager.zip` from the Releases page.
2. Unpack the zip into one folder.
3. Double-click `Run-PackageManager.cmd`.

The launcher finds `PackageManager.ps1` in the same folder. You do not need to type any paths.

You can also start the script from a PowerShell window:

```
powershell -ExecutionPolicy Bypass -File .\PackageManager.ps1
```

## Files

| File | Purpose |
|---|---|
| `PackageManager.ps1` | The window and the logic. |
| `managers.txt` | The commands for each package manager. |
| `Run-PackageManager.cmd` | The double-click launcher. |

## Change the commands

Open `managers.txt` in a text editor. Each `[section]` is one package manager. You can turn a manager on or off with `enabled = true` or `enabled = false`. You can also change the list, update and uninstall commands. The comment lines at the top of the file explain each key.

The script runs the commands in `managers.txt` as PowerShell code. Only use a `managers.txt` file that you trust.

## When a command is not on PATH

If a manager command is not on PATH, the script can still find its tools:

- `fallback` lists folders to read. The script reads packages from these folders.
- `fallbackcmd` lists full paths to the manager program. The script uses this path for update and uninstall.

Examples: npm, bun, pnpm, pipx, uv, cargo, gem, dotnet, winget and scoop have fallback folders. The npx section reads the npx cache folder. The npx cache holds cached downloads, not real installs. It has no update or uninstall commands.

The fallback paths are common Windows locations. If your manager is in a different place, edit the path in `managers.txt`.

## Limits

- The `irx` commands and output format are not confirmed. Check them with `irx list` and `irx --help`.
- The winget fallback reads only the `WinGet\Packages` folder. That folder holds portable installs. Winget does not keep a file list for other installs.

## License

GNU General Public License v3.0. See [LICENSE](LICENSE).
