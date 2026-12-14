# cursor-resize-window

Hold **Control** and drag with the **left mouse button** to move or resize a macOS window. The pointer stays where you put it. The utility does not activate or raise the target application.

| Where you press | Result |
| --- | --- |
| Center | Move the window |
| Top or bottom | Change height |
| Left or right | Change width |
| A corner | Change both dimensions |

The middle quarter of each axis forms a cross. The grid highlights the zone chosen at mouse-down and follows the window bounds reported by Accessibility. Crossing a grid line during the drag keeps the original handle.

The mouse filter stays off until you press Control alone. Ordinary title-bar drags stay with macOS.

A drag starts after 3 points of travel and lasts until you release the left button. For a Control-click, the app receives the original press on release. If you start dragging with different modifiers or press another mouse button before reaching the threshold, the app receives the original press first.

The utility writes the owning window’s Accessibility position and size directly. It does not hide or warp the cursor, click a title bar, or synthesize a resize gesture. Old `TitleBarYOffsets` preferences have no effect. Native tiling gestures remain available through the actual title bar.

- Moving keeps a portion of the title bar in a display’s work area. Resizing normally leaves 8 points at the screen edge and preserves any smaller starting gap.
- Windows can impose size limits. When resizing from the top or left, the utility anchors the opposite edge using the size the app accepts. If the window repeatedly refuses to move, the utility tries to restore its previous size and stops resizing for this drag.
- Full-screen windows, modal dialogs, unsupported handles and uncertain or slow window lookups pass through. Apps that ignore Accessibility writes may still reject an operation.
- When an app has enhanced Accessibility animations enabled, the utility temporarily disables them for the frame update and restores the previous value immediately afterward.

## Install

Requires macOS 13 or later. Homebrew builds from source with Xcode 16 or later and Swift 6.

```sh
brew tap zuozh11/tap
brew install cursor-resize-window
```

### Background service

Start the service now and at login.

```sh
brew services start zuozh11/tap/cursor-resize-window
```

Grant Accessibility access in **System Settings → Privacy & Security → Accessibility**. The service runs from the stable path below. Use **⇧⌘G** in the file picker to add it. If the event tap is unavailable, also check Input Monitoring.

```text
~/Library/Application Support/cursor-resize-window/cursor-resize-window
```

Restart after granting permission or upgrading, then check the service status.

```sh
brew services restart zuozh11/tap/cursor-resize-window
brew services list
```

### Run in the foreground

This stops the background service and disables startup at login. Run the same signed copy in the terminal until you press Control-C. To resume automatic startup, use the background start command above.

```sh
brew services stop zuozh11/tap/cursor-resize-window
"$(brew --prefix cursor-resize-window)/libexec/run-service.sh"
```

### Keep permission across upgrades

Before first launch, you can create a local signing identity named `cursor-resize-window-signing` from a checkout of this repository.

```sh
scripts/create-signing-certificate.sh
```

The service wrapper copies a changed binary to the stable path and signs it with this identity outside the Homebrew build sandbox. A stable identity helps macOS retain the Accessibility grant. Without the certificate, ad-hoc builds may need approval again after an upgrade.

## Development

```sh
swift build
swift test
swift build -c release
```

The CLI accepts no arguments. Only one instance can run per user. With the service stopped, use `swift run cursor-resize-window` for a foreground development build.

For manual verification, check Control-click, ordinary dragging and text selection, then try a fast center drag followed by a pause, an immediate reverse drag, a resize against the minimum size and a move across displays. Check the actual window bounds and focus as well as the preview.
