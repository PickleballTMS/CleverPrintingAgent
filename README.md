# Clever Printing Agent (Native)

Native Mac and Windows print spoolers for Clever TMS. These apps poll the tournament print queue, download scorecard PDFs, and print them on a local printer.

The previous Electron app lived under `legacy-electron/` and is deprecated because Chromium printer APIs and bundled Sumatra/Edge fallbacks were unreliable across OS updates.

## Platforms

| Platform | Stack | Installer |
|----------|-------|-----------|
| macOS 13+ | SwiftUI + PDFKit / `lp` | `CleverPrintingAgent-mac.dmg` |
| Windows 10/11 x64 | .NET 8 WPF + Shell print | `CleverPrintingAgent-win.exe` |

Works with any OS-installed printer (not HP-only).

## Setup (tournament day)

1. In Clever Command Center → **Printing**, generate/copy the tournament API key.
2. Choose an **Auto-print trigger**:
   - Off
   - Print when match enters Court Desk queue
   - Print when match is assigned to a court
3. Download and install the Mac or Windows agent.
4. Open the agent and set:
   - **Server base URL** — your TMS API origin (e.g. `https://api.example.com`)
   - **API key** — from the Printing page
   - **Default printer**
5. Click **Start** and leave the agent running.

## Local development

### macOS

```bash
cd macos
brew install xcodegen   # once
xcodegen generate
open CleverPrintingAgent.xcodeproj
```

After pulling logo/icon changes, regenerate the Xcode project (`xcodegen generate`), clean build folder in Xcode, then run again. If the Dock still shows the generic grid icon, quit the agent and run `killall Dock`.

### Windows

```powershell
cd windows\CleverPrintingAgent
dotnet restore
dotnet run
# or publish:
dotnet publish -c Release -r win-x64 --self-contained true
```

## TMS API contract

Same endpoints as the Electron agent:

- `GET /api/command-center/printing/pending-jobs`
- `POST /api/command-center/printing/jobs/:id/status`
- `POST /api/command-center/printing/heartbeat`
- `GET /api/print-jobs/health`

Auth: `X-API-Key` / `Authorization: Bearer <key>`.

## CI / releases

GitHub Actions workflow `.github/workflows/build-native.yml` builds Mac DMG and Windows EXE on tag push (`v*`) or manual dispatch.

## Layout

```
macos/          SwiftUI app + XcodeGen project.yml
windows/        .NET 8 WPF app
legacy-electron/  Deprecated Electron implementation
releases/       Historical Electron installers (optional)
```
