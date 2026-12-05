# Changelog

All notable changes to Cider are documented here. The format follows
[Keep a Changelog](https://keepachangelog.com/en/1.1.0/) and versions follow [Semantic Versioning](https://semver.org/).

## [1.7.0] — 2026-12-05

### Added
- **DirectX 12.** DirectX 12 games run with Apple's D3DMetal (from the Game Porting Toolkit) in an optional second engine, a Wine build with CrossOver's changes. Cider offers it the first time a DirectX 12 game is played (192 MB download, about 930 MB on disk; Settings → Graphics to install or remove it). It shares Cider's Windows with the normal engine, so Steam, games, saves and the Steam login are the same; Steam restarts on the right engine when needed. A per-game *Graphics engine* setting picks the engine by hand. Needs macOS 26 or later.
- **Epic Games and GOG.** New sections in the sidebar: sign in with the store's own page, see your library (including Epic's free games) and install games into Cider. Installed games go to the library with their cover art and start through the store's tool, so Epic games get their sign-in. Uses the open-source tools Heroic uses on Linux, legendary and gogdl, bundled in Cider.
- Games that ship Easy Anti-Cheat or BattlEye say so on their page and when you press Play: those anti-cheats don't run on a Mac, so the game will most likely not start.
- **Controllers.** Settings → Controllers lists the controllers connected to the Mac (with battery) and *Test in Windows* shows which ones Windows games see. A game's page shows the connected controller and whether the game supports controllers.

### Fixed
- Games from outside Steam (and from Epic or GOG) said "Opening Steam and the game…"; they now say "Opening <game>…", and if nothing opens within a minute Cider says so instead of waiting four minutes.
- Epic Games games didn't start: legendary looked for CrossOver on macOS. Sign-in codes are no longer written to Cider's log.

## [1.6.0] — 2026-12-05

### Added
- **Game launchers work.** Programs built on Chromium (CEF, Electron, Qt WebEngine), which is most launchers (HoYoPlay, and other stores and game launchers), opened as a blank white window. Cider's Wine now notices when a program loads Chromium and has it draw in its own process, however the program was started: from Cider, by its installer, or when it restarts itself to update. Steam is unaffected. Set `CIDER_NO_CHROMIUM_FIX=1` to turn it off.
- **Cider finds what installers and launchers install.** After an installer finishes, the program its shortcuts open (the game or its launcher) comes first in the list, with its real name. When a launcher later installs a game and creates a shortcut, a banner offers to add it to the library.

### Fixed
- Installers froze when they created a desktop shortcut, and games could freeze the first time they saved to Documents: Wine linked those folders to the Mac's Desktop, Documents, Downloads, Music, Pictures and Movies, macOS asked for permission, and the program waited until someone answered. They are now ordinary folders inside Cider's Windows (existing setups are converted when Cider opens). Installers also no longer leave .lnk files on the Mac's desktop.
- Installers that unpack a helper program and run it by name (HoYoPlay's "Failed to unzip file") failed when Cider was opened from some terminals or developer tools, which set `NoDefaultCurrentDirectoryInExePath`. Cider no longer passes it to Windows programs.
- Wine no longer creates Mac apps and menu entries for Windows shortcuts (winemenubuilder is off).

## [1.5.0] — 2026-12-05

### Added
- **Uninstall games.** *Uninstall…* in a game's menu (and in the card's right-click menu) deletes its files and frees the space. Steam games: the game folder, its manifest and its caches in Cider's Steam library (Steam closes for a moment so it doesn't put the game back). Games installed with an installer inside Cider: the folder the installer created. A confirmation shows the folder and how much space it frees. Games whose files live outside Cider are only removed from the library.
- **Your own cover.** *Choose Cover Image…* in a game's menu, the *Change Cover* button that appears over the cover, or dropping an image on it. Covers show in the library, the game page and the sidebar, and *Use the Original Cover* goes back.
- Installer banner: while an installer runs, a banner shows what it's doing (opening, waiting for you, looking for the game), brings the installer's window to the front, and has *Show Installer* and *Cancel*.

### Changed
- Adding an .exe that looks like an installer (by name or by the Inno Setup / NSIS / InstallShield / WiX / 7-Zip markers inside) asks whether to install it or add it as a game, instead of adding the installer itself to the library.
- Installers that sit in Downloads, Desktop, Documents, iCloud Drive or an external disk are copied into Cider's folder before they run (an instant APFS clone on the same disk). Wine reading from those folders made macOS ask for permission and the installer hung silently until someone answered.
- After adding a game, its page opens. Adding a file that isn't a Windows program, or that Cider can't read, says so.
- When an installer finishes without installing anything new, Cider says so (with the error code if it failed) instead of a generic message. New executables are listed largest first, so the game is usually the first one.

### Fixed
- Clicking *Library* in the sidebar while a game's page was open didn't go back to the library.

## [1.4.2] — 2026-11-25

### Fixed
- Download progress: the update window (and the Steam installer download) stayed at 0 % and then jumped straight to *Installing*. Progress now updates as the file downloads. Takes effect from the next update onwards, since the download runs in the version you already have.

## [1.4.1] — 2026-11-25

### Fixed
- The search field now keeps a gap to the window's right edge, so it no longer sits on top of the scroll bar. The scroll bar goes back to running the full height of the page (1.4.0 had moved it below the toolbar).

## [1.4.0] — 2026-11-25

### Added
- Close a running game from Cider: hover the **Playing** button to turn it into **Close Game**, then confirm. Steam stays open.

### Changed
- Cider checks for updates every time it opens (it used to check at most once a day).

### Fixed
- The scroll bar no longer runs under the search field in the toolbar.

## [1.3.1] — 2026-11-25

### Fixed
- Release notes in the update window now show section headings as bold text instead of raw Markdown (`### Added`).

## [1.3.0] — 2026-11-25

### Added
- In-app updates: Cider checks GitHub Releases, downloads the new DMG, verifies it, replaces itself and relaunches.
- English source strings with Spanish as the default app language.

### Changed
- Build scripts no longer assume machine-specific toolchain paths (`scripts/local.env.example`).

## [1.2.1] — 2026-11-25

### Fixed
- Cider used ~45 % CPU in the background while a game was running because of a looping status animation. Status indicators are now static and decorative animations pause when Cider is not in front.

### Added
- *Hide Cider while playing* (on by default): Cider steps aside when a game starts and comes back when it closes.

## [1.2.0] — 2026-11-25

### Added
- Steam is optional during setup ("Not now, continue without Steam") and can be installed later from the Steam section.
- *Settings* button in each game's header that scrolls to that game's settings.

### Changed
- Friendlier wording everywhere; the automatic-tuning card explains what Cider does in plain language.
- Removed advanced options (launch arguments, MSync toggle) from the UI.

## [1.1.1] — 2026-11-25

### Fixed
- Steam's first-run updater could hang on "Checking for available updates"; a watchdog now restarts it after two minutes without progress.

## [1.1.0] — 2026-11-25

### Added
- Games from outside Steam: add a `.exe` (button, drag and drop, *Open With*), or run an installer and pick the game it installed. Artwork is matched on the Steam store automatically.

## [1.0.0] — 2026-11-25

### Added
- First release: guided setup (Rosetta 2, game engine, Steam), Steam library with artwork, Direct3D 10/11 → Metal via DXMT, per-game fixes, macOS window controls for games, render resolution, anti-cheat-free launch for supported games.
