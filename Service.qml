import QtQuick
import Quickshell
import Quickshell.Io

// Headless half of taotan.apptime. It keeps the usage sampler alive and
// asks the Python helper whether the curfew lock should be applied.
Item {
  id: root

  readonly property string helper: Quickshell.env("HOME") + "/.config/omarchy/plugins/taotan.apptime/app_time.py"

  // The sampler writes one row per second and flushes every ten seconds.
  // A crash or shell restart loses at most those ten seconds.
  Process {
    id: tracker
    command: ["python3", root.helper, "track"]
    running: true
    onExited: function(code) {
      console.warn("taotan.apptime: tracker exited with", code, "- retrying shortly")
    }
  }

  Timer {
    interval: 60000
    running: true
    repeat: true
    onTriggered: {
      if (!tracker.running) tracker.running = true
    }
  }

  // One check every 15s. The helper itself decides when a re-lock is due and
  // gives a parent a grace period to enter the override code after unlocking.
  Timer {
    interval: 15000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: {
      if (!checkProc.running) checkProc.running = true
    }
  }

  Process {
    id: checkProc
    command: ["python3", root.helper, "curfew-check"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        const verdict = String(text || "").trim()
        if (verdict === "lock" && !lockProc.running) lockProc.running = true
      }
    }
  }

  Process {
    id: lockProc
    command: ["omarchy-system-lock"]
  }
}
