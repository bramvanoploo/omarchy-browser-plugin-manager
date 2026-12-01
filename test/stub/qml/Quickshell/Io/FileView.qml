import QtQuick
QtObject {
  property string path: ""
  property bool printErrors: true
  property bool atomicWrites: false
  property bool watchChanges: false
  property bool blockLoading: true
  signal loaded()
  signal loadFailed(var error)
  signal fileChanged()
  signal saved()
  signal saveFailed(var error)
  function text() { return "" }
  function write(text) {}
  function refresh() {}
  function reload() { refresh() }
  function close() {}
}
