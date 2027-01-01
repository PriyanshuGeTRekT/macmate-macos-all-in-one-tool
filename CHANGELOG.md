# Changelog

## 1.1.3

- MacMate uses far less energy in the background: about an eighth of the power, and a quarter of the CPU time and wake-ups, of 1.1.2 while the Mac is idle
- Battery, system and mouse readings wait for a signal from macOS or slow down while the panel is closed, and run at full speed as soon as it opens
- Key presses, scrolling and media keys only reach MacMate when a feature that is switched on needs them
- Fixed: mouse speed, mouse acceleration and key remapping were lost when a mouse or keyboard was reconnected while MacMate was running
- Fixed: memory use grew slowly with every scroll and key press
- Fixed: what a newly started process used before its first reading was missing from its app's energy use
- Fixed: drag-to-edge snapping could pick the wrong display where two displays meet

## 1.1.2

- Accessibility and other permissions are kept when you update from this version on. Updating to it can still ask for them one last time

## 1.1.1

- Turning off mouse acceleration now works: macOS silently refused the old setting. It applies to external mice only; the trackpad keeps its acceleration
- Mouse speed and acceleration come back after reconnecting the mouse or waking the Mac, and return to the system setting when you switch them off or quit
- MacMate says so when a mouse does not accept the pointer settings
- The update check uses the new address of the repository

## 1.1.0

- Battery history: charge level over 24 hours or 7 days, and the apps that used the most energy
- Alerts when an app suddenly uses a lot of energy on battery
- Battery levels of AirPods, mice, keyboards and trackpads
- Sound tab with per-app volume, output and input device switching
- Hardware brightness for external monitors over DDC/CI, brightness keys for the display under the pointer
- Window thumbnails in the ⌥Tab switcher and window previews when hovering the Dock
- Caps Lock as a Hyper key and key remapping (Mouse & Keyboard tab)
- Calendar tab with the next meeting, Join buttons, alerts and an optional menu bar countdown
- Startup items manager, leftovers of deleted apps, and a large & old file finder
- Every global shortcut can be changed
- In-app updates, Homebrew cask, website, CI build check

## 1.0.0

First release.

- Battery percentage in the menu bar with per-app energy in watts and drain rate
- Window tiling with keyboard shortcuts, drag-to-edge snapping and an ⌥Tab window switcher
- Third-party mouse support: reverse scroll, smooth scrolling, button remapping, pointer options
- Keep awake for a set time or indefinitely
- System monitor: CPU, memory, network, GPU, storage, top processes
- App uninstaller that also removes leftover files, and a junk cleaner
- Clipboard history, screen text capture, color picker, microphone mute, keyboard cleaning lock,
  hold-⌘Q-to-quit, Finder cut and paste, display dimming and quick system toggles
