import QtQuick
QtObject {
  property bool active: false
  property var windows: []
  property bool focusWhenClosed: true
  signal cleared()
}
