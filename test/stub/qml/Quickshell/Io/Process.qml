import QtQuick
// Stub of Quickshell.Io Process (see quickshell-io.qmltypes for the real
// surface). Never starts a process; signals never fire.
QtObject {
  property var command: []
  property string workingDirectory: ""
  property var environment: ({})
  property bool clearEnvironment: false
  property bool running: false
  property int processId: -1
  property var stdin: null
  property var stdout: null
  property var stderr: null
  property bool stdinEnabled: false
  signal started()
  signal exited(int exitCode, int exitStatus)
  signal streamFinished()
  function start() {}
  function stop() {}
  function close() {}
  function write(data) {}
}
