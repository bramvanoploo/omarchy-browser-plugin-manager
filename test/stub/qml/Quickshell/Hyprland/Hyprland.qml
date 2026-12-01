pragma Singleton
import QtQuick
// Stub of the Quickshell.Hyprland singleton. qs.Commons Style.qml only uses
// it as a Connections target for rawEvent (configreloaded); the stub never
// emits, so Style keeps its hyprctl-read defaults.
QtObject {
  signal rawEvent(var event)
  property var workspaces: null
  property var focusedWindow: null
  property var activeWorkspace: null
}
