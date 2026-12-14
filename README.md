# cursor-resize-window

`cursor-resize-window` is a small macOS utility that recreates yabai-style window dragging without running yabai itself. Hold `ctrl`, left-click anywhere in a window, and drag to resize from the selected edge or corner or to move it from the center.

## Install

```sh
brew tap zuozh11/tap
brew install cursor-resize-window
```

The app uses macOS Accessibility APIs and a global event tap. On first run, approve your terminal or Homebrew service host in System Settings > Privacy & Security > Accessibility. If the event tap cannot be created, also check Input Monitoring permissions.

## Keeping Accessibility Permission Across Upgrades

Homebrew rebuilds the binary on every upgrade, and the build is ad-hoc signed, so its code hash changes and macOS treats each build as a new app, asking for Accessibility approval again. To avoid that, create a self-signed code-signing certificate named `cursor-resize-window-signing` once:

```sh
scripts/create-signing-certificate.sh
```

The Homebrew service runs the binary from a stable path (`~/Library/Application Support/cursor-resize-window/cursor-resize-window`). On startup it copies the installed binary there and signs it with that identity whenever the installed binary changes; the signing runs outside Homebrew's build sandbox, which cannot read the keychain. macOS ties Accessibility approval to the binary's location, so the stable path together with the stable signing identity lets the approval survive upgrades: approve `cursor-resize-window` in System Settings > Privacy & Security > Accessibility once, and later upgrades replace the file at that path with a newly signed build. Without the certificate the copy stays ad-hoc signed and each upgrade needs a new approval.

Stale entries left behind by older ad-hoc installs can be removed from the Accessibility list.

To run the utility in the foreground, use the same wrapper so the stable signed copy is used:

```sh
/opt/homebrew/opt/cursor-resize-window/libexec/run-service.sh
```

## Usage

Run in the foreground:

```sh
cursor-resize-window
```

Then hold `ctrl`, left-click a window, and drag to resize or move it.

A red dot tracks the rewritten mouse position that macOS receives during native movement and resizing. During any native drag, the utility temporarily replaces the system cursor with a matching shadow cursor that stays under the user's pointer while the red dot marks the real title-bar, edge, or corner position. A 3-by-3 preview shows the resize regions, highlights the selected region, and follows the window for the entire gesture. This feedback is not shown for Accessibility-based fallback resizing.

The shadow cursor follows the pointer size in System Settings > Accessibility > Display > Pointer. Changes apply on the next drag without restarting the utility. Both its image and hot spot scale together to keep the pointer aligned. This reads macOS's undocumented `com.apple.universalaccess` / `mouseDriverCursorSize` preference; if unavailable or invalid, the shadow cursor uses its normal size.

The middle quarter of each axis forms a cross-shaped region: the left and right arms resize width, while the top and bottom arms resize height. The four outer corner regions resize both axes. Dragging from the center intersection moves the window freely in any direction.

The utility redirects the drag to the selected macOS resize edge, corner, or title bar so Window Server performs the operation whenever that target is in the same display's visible area as the pointer. Native resizing normally leaves 8 points between the window edge and the display’s visible boundary. If an edge starts closer, that initial gap becomes its limit for this gesture. For example, a flush window can shrink by a single point without first jumping inward by 8 points. Center movement stays within the connected screens without additional edge insets, allowing the simulated pointer to reach the screen top. If a resize target is outside the visible area or on another display, it falls back to updating the window frame through the Accessibility API. Moving is native-only. If neither title-bar location is usable on the pointer’s display, the original gesture passes through.

Shadow cursor mode dynamically uses private macOS Window Server symbols to let this background utility hide the real cursor during native movement and resizing. If those symbols are unavailable or cursor hiding fails, movement safely falls back to the visible system-cursor warp behavior and resizing keeps its original event translation. Because these private symbols are not API-stable, a future macOS release may disable shadow cursor mode without notice.

Center dragging waits 10 ms after the simulated mouse-down before sending the first drag event, giving the app time to process the title-bar press. When you press while moving through the center, the utility carries travel from the original press into the title-bar coordinates, including when you pause with the button held. If the first movement would jump beyond the button gap while the mouse is held, the utility starts with a step of at most 2 points near the press. About 8 ms later it sends the latest position, even if you stopped moving. Without button geometry, this applies to movement of at least 20 points or movement outside the window. A quick release follows any buffered movement. Edge and corner resizing starts immediately.

After releasing a center drag, the real cursor remains hidden for another 20 ms before returning to the shadow cursor position. During a native drag the grid follows the actual window bounds, including app size limits and changes made by tiling tools. The utility samples only the matched Window Server window about every 8 ms on the main actor outside the input callback, even when the pointer pauses. Sampling stops on release or cancellation. If no window ID can be matched, the grid estimates movement from pointer displacement.

## Per-app Title-bar Offset

The utility asks the clicked control for its owning Accessibility window before walking its parents. This keeps deeply nested content linked to the correct title bar, even when a companion window covers the same rectangle. When multiple Window Server windows match, the utility uses the optional private macOS function `_AXUIElementGetWindow` to identify the owner. If that function is unavailable and the bounds are ambiguous, the preview uses pointer displacement.

Center movement starts the native drag at the midpoint of the gap between the yellow and green window buttons, vertically centered within their shared height. Button positions come from Accessibility's window minimize-button and zoom-button attributes. The target is checked against the current window position at the start of a drag so a quick re-grab can follow a moving window. The red dot shows the selected target; this point is not guaranteed to be draggable in every app.

When either button position is unavailable or there is no valid gap between them, movement uses the original mouse-down X coordinate and a default offset of 3 points below the window's top edge. If a known gap is off the pointer’s display or outside its visible area, the same fallback is considered only when Accessibility identifies a background element belonging to the original window. An exposed button, tab or different window will not be clicked in that case. The check happens before mouse-down, and the utility never retries a click after delivery.

Per-app title-bar offsets configure this fallback only.

Set an override using the app's bundle identifier. For example, to try a 2-point offset for Chrome:

```sh
defaults write com.zuozhi.cursor-resize-window TitleBarYOffsets -dict-add com.google.Chrome -float 2
brew services restart zuozh11/tap/cursor-resize-window
```

Run the same command with another bundle identifier to add an app without replacing existing overrides. Offsets are in macOS points (pt), limited to 0–15. Apps without a numeric override use 3 pt. Settings load when the utility starts; restart a foreground instance after changing them as well. Overrides affect only center movement when the button gap cannot be used.

To clear all overrides and return to the 3-point default:

```sh
defaults delete com.zuozhi.cursor-resize-window TitleBarYOffsets
brew services restart zuozh11/tap/cursor-resize-window
```

## Service Commands

Start now and automatically run at login:

```sh
brew services start zuozh11/tap/cursor-resize-window
```

Stop and disable automatic login startup:

```sh
brew services stop zuozh11/tap/cursor-resize-window
```

Restart after upgrading:

```sh
brew services restart zuozh11/tap/cursor-resize-window
```

Check service state:

```sh
brew services list
```

## Development

```sh
swift build
swift test
swift run cursor-resize-window
```

To verify title-bar targeting in a running app with standard window buttons, run the read-only check below from a terminal with Accessibility access. It compares the center hit, the button gap and the preview window ID against the app's main window. It leaves the pointer and window in place. Actual movement still needs a live drag.

```sh
mkdir -p .build
swiftc -swift-version 6 Sources/CursorResizeWindowCore/*.swift Tests/Integration/TitleBarTargetCheck.swift -o .build/title-bar-check
.build/title-bar-check com.electron.lark
```

To check rapid consecutive Accessibility resizes, run this from a terminal with Accessibility access. The check opens and closes two temporary test windows and compares their final sizes. It leaves the running service alone.

```sh
mkdir -p .build
swiftc -swift-version 6 Sources/CursorResizeWindowCore/AXFrameApplier.swift Tests/Integration/AXResizeCheck.swift -o .build/ax-resize-check
.build/ax-resize-check
```
