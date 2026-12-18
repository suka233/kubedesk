# Windows desktop launcher and service

Run `just windows-installer` with the target libvpx libraries, Python 3.11 or
newer, and NSIS. On Windows, install the x64 MSVC toolchain and put `python` and
Git for Windows' `sh` on `PATH`. On macOS, install cargo-xwin and use `python3`.
Put `makensis` on `PATH` or set `MAKENSIS` to the compiler executable. Set
`KD_VPX_LIB_DIR`, `KD_VPX_INCLUDE_DIR` and `KD_VPX_STATIC=1` for the Windows
library build.
Set `KD_BRAND_FILE` to the channel's brand TOML when packaging for distribution.
Without it, `config/brand.example.toml` supplies the development identity
(`KubeDesk Dev`, `com.usekube.kubedesk.dev`) and leaves the server unset. Set
`KD_DESKTOP_APP_DIR` to the Windows Flutter release directory containing
`KubeDesk.exe`, the DLLs and `data`. Set `KD_DESKTOP_APP_EXE` if the Flutter
executable has a different filename.

The Windows release workflow builds on `v*` tags and can also be run manually
with an existing tag that includes the release configuration. It builds with
`config/brand.official.toml` and the Cargo workspace version. The unsigned
installer is available as the `windows-installer-unsigned` workflow artifact
and as an asset on the matching GitHub Release. A new Release starts as a draft.

The target Windows machine needs the Microsoft Visual C++ x64 runtime
(`VCRUNTIME140.dll`). The installation checks for it before copying files.

## Virtual display driver

Use Windows 10 version 2004 or newer on x64. Build the package with
`powershell -File native/windows/virtual-display/build.ps1` from the repository
root. It requires Visual Studio 2022 C++ Build Tools and a Windows SDK. The
script restores the WDK NuGet package and creates the unsigned catalog. Pass
`-WdkContentRoot` to use a local copy of the package's `c` directory.

Set `KD_VIRTUAL_DISPLAY_DIR` to the driver package directory before building
the installer. A new installation copies the package. In an elevated console
in the installation directory, use `.kubedesk.exe virtual-display setup`
to install the driver, `.kubedesk.exe virtual-display status` to inspect it
and `.kubedesk.exe virtual-display remove` to remove it. Setup uses a trusted
catalog signature when available. Otherwise it signs the catalog locally,
adds the public certificate to the machine's trusted roots and publishers,
and deletes the private key.

Upgrades refresh an installed driver. Driver setup failures on upgrade are
reported in `virtual-display-install.log` under the installation directory.
Driver removal and app uninstall remove the local certificate.

Run the end-to-end check from an elevated physical console with a built driver
package and Windows CLI.

```powershell
powershell.exe -NoProfile -File deploy/windows/verify-virtual-display.ps1 -PackageDir target/windows-virtual-display/package -Cli target/x86_64-pc-windows-msvc/release/kubedesk.exe
```

Add `-TestPrimary` to verify primary-display selection and restoration. This
temporarily changes the primary screen on the local desktop.

For service hosts, administrators can opt in through `agent.toml` under
`[host_security]` with `allow_remote_virtual_displays = true`. Restart the
service to apply this setting.

## Install and run

The build emits `<product>-<version>-windows.exe` and its SHA-256 manifest in
`target/windows-installer/`. Double-click the executable to run the desktop app
with your normal privileges. It verifies and reuses the extracted files under
`%LOCALAPPDATA%\<product>\run\<version>`. Pass a quoted `kubedesk://guest` link
as an argument to open it in the running app. Installation registers the
protocol for Windows to open these links directly.

Run the following from an elevated PowerShell session. Set `$productName` and
`$applicationId` to `product_name` and `application_id` from `brand.json`.

```powershell
$setup = Get-Item '.\*-windows.exe'
$productName = 'KubeDesk Dev'
$applicationId = 'com.usekube.kubedesk.dev'
$install = Join-Path $env:ProgramFiles $productName
$tag = [guid]::NewGuid().ToString('B')
$result = Start-Process $setup.FullName -ArgumentList "/S /DESKTOP /STATUS=$tag /D=$install" -Wait -PassThru
$result.ExitCode
Get-Content "$env:WINDIR\Temp\${applicationId}-$tag.status"
& "$install\kubedesk-agent.exe" stop
& "$install\kubedesk-agent.exe" start
$tag = [guid]::NewGuid().ToString('B')
Start-Process "$install\uninstall.exe" -ArgumentList "/S /STATUS=$tag" -Wait
Get-Content "$env:WINDIR\Temp\${applicationId}-$tag.status"
```

`/install` requests elevation when needed. `/S` is the silent deployment entry
point. Add `/DESKTOP`
for a desktop shortcut or `/NOSERVICE` for an installation that hosts in the app.
For a first installation, `/D=` selects an empty dedicated directory under an
administrator-managed parent. Place `/D=` last and leave its value unquoted,
including paths with spaces. An existing installation uses its recorded path.
Setup returns 0 on success, 1 on failure, or 1223 when elevation is cancelled.
The status file reports the copy and service phases, then `done` or an error.

Double-click the launcher to upgrade an existing installation. Confirming closes
desktop app instances running from the installation directory in every Windows
session. When setup finishes, the launcher opens the installed app in the
initiating user's session.
Silent `/S` returns after setup. If copying fails after setup stops a running
service, the status file also records the result of restarting that service.

Close the installed app before starting command-line removal. The uninstaller
continues in a temporary process, so use the status file to confirm completion.
Removal preserves device data. Add `/PURGE` to erase the recorded service state.

The portable app and the installed app use the same user preferences. The first
service installation can adopt the portable device key and its saved registration.
An existing service keeps its own identity. When the service is running, the app
hosts through it and uses its own controller identity for outgoing connections.

The service name is `<application_id>.agent`; its display name is
`<product_name> Agent`. It auto-starts as LocalSystem. `install`, `uninstall`,
`start`, `stop` and `run` are also available directly on `kubedesk-agent.exe`.
`--data-dir` resolves a custom service data location during installation.
`run` is a foreground debug mode; privileged desktops still require SYSTEM.

Service settings and `agent.log` are in `%ProgramData%/<product_name>`.
Copy `agent.example.toml` there as `agent.toml` while the service is stopped.
The default approval mode asks the logged-in user. Before login, requests
requiring confirmation are refused. To allow unattended access, provision a
fixed-password verifier in this directory using the CLI while the service is
stopped, then set `unattended = true`. Server policy can still require a
confirmation. Passwords are not part of installer command lines or scripts.

The service can grant screen, input, chat, files, clipboard, terminal and
tunnel permissions, intersected with server policy and local approval. The
confirmation dialog lists the requested permissions. Terminal and tunnel
remain disabled when the server policy disables them. File, clipboard and
ConPTY resources run in a dedicated process using the active console user's
token, environment and interactive desktop. File access defaults to that
user's home; `file_root` in `agent.toml` can restrict it to an absolute directory.
Normal path containment checks still apply. The service
uses the shared core authentication, policy and session runtime; the desktop
helper implements its platform resource interfaces over an authenticated
local pipe. Raw pixels currently cross that pipe in both directions before
encoding in the helper, so high-resolution performance requires measurement.

A locked session retains the same logged-in user and its resources. Signing
out or switching console users retires the old resources. When no console
user is logged in, these feature channels report `unavailable` without
disconnecting screen or chat. After signing in, open a new file queue, terminal or tunnel;
clipboard synchronization can be enabled again. Existing resources remain
bound to their original login. Tunnel connections originate in the service,
retain their loopback target restriction, and close when the user is unavailable.
An established tunnel is a raw byte stream: retirement closes it with EOF;
new tunnel connections report `unavailable` before entering byte mode.

Ctrl+Alt+Delete on the authorized input channel invokes the system SAS library
from the service. Installation saves the exact previous registry type, bytes,
or absence of `SoftwareSASGeneration`; repeated installs retain this snapshot.
Uninstall restores it before deleting the backup. The inbound firewall rule
allows only UDP for the service executable.

The native user process displays confirmation dialogs and an active-control
bar with a Disconnect button. Closing the bar also disconnects current
sessions. The service process does not create windows.

## Read-only uninstall checks

Copy `verify-uninstall.ps1` and `brand.json` outside the installation directory
before installing. Capture the baseline before installation, using the exact
intended installation and data directories:

```powershell
.\verify-uninstall.ps1 -CaptureBaseline -BrandFile .\brand.json -InstallDir $install > .\before.json
# Install, exercise the service, and uninstall; wait for each process to exit.
.\verify-uninstall.ps1 -BaselinePath .\before.json
# For an uninstall with /PURGE:
.\verify-uninstall.ps1 -BaselinePath .\before.json -Purged
```

The script reads services, native-view registry keys, common shortcuts,
firewall rules, directories and exact SAS bytes. It changes none of them.
It emits JSON and exits nonzero on a failed check or an unavailable query.
It requires a baseline to claim policy restoration. Use a clean dedicated
installation directory and keep the baseline outside it.

Validate Windows 10/11 with normal desktop control, a locked session, the
login screen, Ctrl+Alt+Delete, a UAC secure-desktop prompt, sign-out/sign-in,
fast user switching and RDP disconnection. Cross-compilation does not verify
these platform behaviors. Windows binaries and installers are unsigned.

## User feature checks

Use a disposable console test account, with the installed service running.
Keep default approval enabled for the first run and approve the listed grants.
Enable terminal/tunnel in the server policy for positive tests, then disable
them again to verify denial. The script never changes policies or credentials.

In that user's non-elevated Windows PowerShell:

```powershell
powershell.exe -STA -File .\verify-user-channels.ps1 -Mode Fixture -FixtureFile .\fixture.json
```

This creates a temporary directory in the user's home and a loopback echo
listener. Keep it open; `quit` removes only its own temporary files and listener.
Copy the JSON to a separate Windows controller desktop, then run:

```powershell
powershell.exe -STA -File .\verify-user-channels.ps1 -Mode Verify -CliPath .\kubedesk.exe -DeviceId device-one -Server https://example.com -FixtureFile .\fixture.json
```

Expected output includes `PASS files, root containment, cmd identity,
PowerShell identity/session, forward bytes`. It checks upload/download contents,
rejects `../`, checks shell SID/home/session against the fixture, and sends
real bytes through `kubedesk forward`. The trailing `kubedesk clip` runs for
60 seconds. While it runs:

1. Type `text` in the target fixture window; paste on the controller and compare
   with `clipboard_text` in the JSON. Copy a different text on the controller;
   `inspect` on the target must display that text.
2. Type `files` on the target, then paste in the controller's Explorer. The
   pasted `download.txt` must contain `user channel fixture`. Copy a new file
   on the controller and paste it in the target's Explorer; compare actual bytes.
   Check large files too. A displayed filename alone does not verify deferred data.

A macOS controller can run the same `kubedesk files`, `term`, `forward` and
`clip` commands directly, using the fixture's relative directory and echo port.
Use Finder for the controller-side paste checks. Running both ends on the same
desktop cannot establish clipboard transfer, because they share one clipboard.

For lock/sign-out tests, use previously configured fixed-password unattended
access so local approval is possible without an unlocked desktop. An optional
`KD_TEST_PASSWORD` environment variable supplies that password to the test CLI;
the script does not print it. Verify existing and new channels while locked;
they must retain the same user identity. After signing out, while no console
user is logged in, run from the controller:

```powershell
.\verify-user-channels.ps1 -Mode Unavailable -CliPath .\kubedesk.exe -DeviceId device-one -Server https://example.com
```

Files, clipboard and terminal must report `unavailable`. Run a forward and
connect to its printed local port to get the same failure. An already open
tunnel must stop carrying bytes. Keep a screen/chat session open across lock,
sign-out and a different console login; it must remain connected. Lock/unlock
must preserve existing user channels. After a different login, repeat Verify
with a new fixture and the new user's SID. Old file
queues, terminals and deferred providers must remain unusable. With terminal
and tunnel disabled at the server, `-Mode PolicyDenied` checks terminal denial;
trigger a forward connection to verify tunnel denial as well.
