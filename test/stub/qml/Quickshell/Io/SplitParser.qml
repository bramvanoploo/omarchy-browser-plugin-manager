import QtQuick
QtObject {
  property string splitMarker: ""
  signal read(var line) // stub never emits; real SplitParser splits process stdout
}
