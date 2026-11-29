import QtQuick
import QtQuick.Controls
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Bar icon + popup for taotan.apptime. The companion Service.qml owns the
// sampler and the curfew lock; this file only displays what the helper reports
// and forwards the parent's override code to it.
Panel {
  id: root
  moduleName: "taotan.apptime"
  ipcTarget: "taotan.apptime"

  readonly property string helper: Quickshell.env("HOME") + "/.config/omarchy/plugins/taotan.apptime/app_time.py"
  readonly property color foreground: bar ? bar.foreground : Commons.Color.foreground
  readonly property color urgent: bar ? bar.urgent : Commons.Color.urgent
  readonly property color surface: Commons.Color.popups.background
  readonly property color accent: Commons.Color.accent
  readonly property string fontFamily: bar ? bar.fontFamily : Style.font.family

  LayoutMirroring.enabled: Commons.I18n.rightToLeft
  LayoutMirroring.childrenInherit: true

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  property string scope: "day"
  property var dayReport: ({})
  property var report: ({})
  property var curfew: ({})
  property string unlockMessage: ""
  property string passwordText: ""
  property bool editingSchedule: false
  property string startHourText: "22"
  property string endHourText: "7"
  property string settingsMessage: ""
  property bool editingPassword: false
  property string newPasswordText: ""
  property string repeatPasswordText: ""
  property string passwordMessage: ""
  property string gateAction: ""
  property string gatePasswordText: ""
  property string gateMessage: ""
  property string verifiedPassword: ""
  property double updatedAtMs: 0

  readonly property var apps: {
    var list = root.report && Array.isArray(root.report.apps) ? root.report.apps : []
    return list.slice(0, 8)
  }
  readonly property double totalSeconds: root.report ? Number(root.report.totalSeconds || 0) : 0
  readonly property double daySeconds: root.dayReport ? Number(root.dayReport.totalSeconds || 0) : 0
  readonly property string topApp: root.dayReport && root.dayReport.topApp ? clean(root.dayReport.topApp, 40) : ""

  readonly property bool curfewActive: root.curfew && root.curfew.active === true
  readonly property bool curfewOverride: root.curfew && root.curfew.override === true
  readonly property bool passwordConfigured: root.curfew && root.curfew.passwordConfigured === true
  readonly property int startHour: root.curfew && Number.isFinite(root.curfew.startHour) ? Number(root.curfew.startHour) : 22
  readonly property int endHour: root.curfew && Number.isFinite(root.curfew.endHour) ? Number(root.curfew.endHour) : 7

  // Every string crossing the process boundary is treated as untrusted.
  function clean(value, max) {
    var s = String(value === null || value === undefined ? "" : value)
    s = s.replace(/[<>&"'\n\r]/g, "").slice(0, max || 60)
    return s
  }

  function duration(seconds, compact) {
    var total = Math.max(0, Math.round(Number(seconds) || 0))
    var hours = Math.floor(total / 3600)
    var minutes = Math.floor((total % 3600) / 60)
    if (compact) {
      if (hours >= 24) return Commons.I18n.formatNumber(Math.floor(hours / 24)) + "d"
      if (hours > 0) return Commons.I18n.formatNumber(hours) + "h" + String(minutes).padStart(2, "0")
      return Commons.I18n.formatNumber(minutes) + "m"
    }
    if (hours >= 24) {
      return Commons.I18n.formatNumber(Math.floor(hours / 24)) + "d " +
        Commons.I18n.formatNumber(hours % 24) + "h"
    }
    if (hours > 0) {
      return Commons.I18n.formatNumber(hours) + "h " + Commons.I18n.formatNumber(minutes) + "m"
    }
    return Commons.I18n.formatNumber(minutes) + "m"
  }

  function clock(epochSeconds) {
    var value = Number(epochSeconds) || 0
    if (value <= 0) return "--:--"
    return Qt.formatTime(new Date(value * 1000), "HH:mm")
  }

  function parseJson(raw, fallback) {
    try {
      var value = JSON.parse(String(raw || ""))
      if (value && typeof value === "object" && !Array.isArray(value)) return value
    } catch (e) {}
    return fallback
  }

  function refresh() {
    if (!dayProc.running) dayProc.running = true
    if (!statusProc.running) statusProc.running = true
    refreshReport()
  }

  function refreshReport() {
    // A scope switch must not let an in-flight report for the old scope land
    // after the new one; restart the reader instead.
    if (reportProc.running) reportProc.running = false
    reportProc.running = true
  }

  function setScope(next) {
    if (root.scope === next) return
    root.scope = next
    refreshReport()
  }

  function submitPassword() {
    var secret = root.passwordText
    if (secret === "" || unlockProc.running) return
    unlockProc.secret = secret
    root.passwordText = ""
    unlockProc.running = true
  }

  // Both edit screens are behind this gate: the password is checked before
  // the fields are even shown, rather than only when saving.
  function openGate(action) {
    if (gateProc.running) return
    if (root.gateAction === action) {
      cancelGate()
      return
    }
    // Nothing to verify before the very first password is created.
    if (action === "password" && !root.passwordConfigured) {
      root.verifiedPassword = ""
      beginEditor(action)
      return
    }
    root.editingSchedule = false
    root.editingPassword = false
    root.gateAction = action
    root.gatePasswordText = ""
    root.gateMessage = ""
    root.verifiedPassword = ""
  }

  function cancelGate() {
    root.gateAction = ""
    root.gatePasswordText = ""
    root.gateMessage = ""
    root.verifiedPassword = ""
  }

  function submitGate() {
    if (gateProc.running || root.gateAction === "") return
    if (root.gatePasswordText === "") {
      root.gateMessage = strings.t("panel.wrongPassword")
      return
    }
    root.verifiedPassword = root.gatePasswordText
    gateProc.secret = root.gatePasswordText
    root.gatePasswordText = ""
    gateProc.running = true
  }

  function beginEditor(action) {
    root.gateAction = ""
    root.gateMessage = ""
    root.editingPassword = false
    root.editingSchedule = false
    if (action === "schedule") {
      root.startHourText = String(root.startHour)
      root.endHourText = String(root.endHour)
      root.settingsMessage = ""
      root.editingSchedule = true
    } else if (action === "password") {
      root.newPasswordText = ""
      root.repeatPasswordText = ""
      root.passwordMessage = ""
      root.editingPassword = true
    }
  }

  function submitSchedule() {
    if (scheduleProc.running) return
    var start = parseInt(root.startHourText, 10)
    var end = parseInt(root.endHourText, 10)
    if (isNaN(start) || isNaN(end) || start < 0 || start > 23 || end < 0 || end > 23) {
      root.settingsMessage = strings.t("panel.badHour")
      return
    }
    // The gate already checked this password; reuse it so the save button
    // does not ask for the same code a second time.
    var secret = root.verifiedPassword
    if (secret === "") {
      root.settingsMessage = strings.t("panel.wrongPassword")
      return
    }
    scheduleProc.command = ["python3", root.helper, "set-curfew", String(start), String(end)]
    scheduleProc.secret = secret
    scheduleProc.running = true
  }

  function submitPasswordSetup() {
    if (passwordProc.running) return
    var fresh = root.newPasswordText
    var repeat = root.repeatPasswordText
    if (fresh === "" || fresh !== repeat) {
      root.passwordMessage = strings.t("panel.passwordMismatch")
      return
    }
    var lines = []
    if (root.passwordConfigured) {
      if (root.verifiedPassword === "") {
        root.passwordMessage = strings.t("panel.wrongPassword")
        return
      }
      lines.push(root.verifiedPassword)
    }
    lines.push(fresh)
    lines.push(repeat)

    passwordProc.command = ["python3", root.helper,
      root.passwordConfigured ? "change-password-stdin" : "set-password-stdin"]
    passwordProc.secretPayload = lines.join("\n") + "\n"
    root.newPasswordText = ""
    root.repeatPasswordText = ""
    root.verifiedPassword = ""
    passwordProc.running = true
  }

  readonly property string barLabel: duration(root.daySeconds, true)
  readonly property string tooltipText:
    strings.t("bar.title") + ": " + duration(root.daySeconds) +
    (root.topApp !== "" ? " · " + strings.t("bar.top") + ": " + root.topApp : "") +
    " · " + strings.t("bar.curfew") + ": " + String(startHour).padStart(2, "0") + ":00"

  readonly property string curfewLabel: {
    if (root.curfewOverride)
      return strings.t("panel.allowedUntil").arg(clock(root.curfew && root.curfew.overrideUntil))
    if (root.curfewActive)
      return strings.t("panel.curfewOn")
    return strings.t("panel.curfewOff").arg(String(startHour).padStart(2, "0") + ":00")
  }

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Component.onCompleted: refresh()

  Timer {
    interval: 30000
    running: true
    repeat: true
    triggeredOnStart: true
    onTriggered: {
      if (!dayProc.running) dayProc.running = true
    }
  }

  Timer {
    interval: 15000
    running: true
    repeat: true
    onTriggered: {
      if (!statusProc.running) statusProc.running = true
    }
  }

  // Keep an open panel current without spawning readers while it is closed.
  Timer {
    interval: 60000
    running: panel.open
    repeat: true
    onTriggered: root.refreshReport()
  }

  Process {
    id: dayProc
    command: ["python3", root.helper, "report", "day"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.dayReport = parseJson(text, {})
    }
  }

  Process {
    id: reportProc
    command: ["python3", root.helper, "report", root.scope]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        root.report = parseJson(text, {})
        root.updatedAtMs = Date.now()
      }
    }
  }

  Process {
    id: statusProc
    command: ["python3", root.helper, "status"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.curfew = parseJson(text, {})
    }
  }

  // The code travels over stdin, never argv, so it is not visible in ps.
  Process {
    id: unlockProc
    property string secret: ""
    command: ["python3", root.helper, "parent-unlock"]
    stdinEnabled: true
    onStarted: {
      write(secret + "\n")
      secret = ""
    }
    onExited: function(code) {
      root.unlockMessage = code === 0 ? strings.t("panel.allowed") : strings.t("panel.wrongPassword")
      if (code === 0) {
        if (!statusProc.running) statusProc.running = true
      }
    }
  }

  // Changing the schedule is a parent action too: the hours are only written
  // after the same password is verified, and the secret goes over stdin.
  Process {
    id: scheduleProc
    property string secret: ""
    command: ["python3", root.helper, "set-curfew"]
    stdinEnabled: true
    onStarted: {
      write(secret + "\n")
      secret = ""
    }
    onExited: function(code) {
      if (code === 0) {
        root.editingSchedule = false
        root.settingsMessage = strings.t("panel.scheduleSaved")
        if (!statusProc.running) statusProc.running = true
      } else {
        root.settingsMessage = strings.t("panel.wrongPassword")
      }
    }
  }

  // Gate for both editors. Nothing is written here; it only decides whether
  // the edit fields are shown at all.
  Process {
    id: gateProc
    property string secret: ""
    command: ["python3", root.helper, "verify-password"]
    stdinEnabled: true
    onStarted: {
      write(secret + "\n")
      secret = ""
    }
    onExited: function(code) {
      if (code === 0) {
        var action = root.gateAction
        root.beginEditor(action)
      } else {
        root.verifiedPassword = ""
        root.gateMessage = strings.t("panel.wrongPassword")
      }
    }
  }

  // First-time setup needs no old password; changing one always does.
  Process {
    id: passwordProc
    property string secretPayload: ""
    command: ["python3", root.helper, "set-password-stdin"]
    stdinEnabled: true
    onStarted: {
      write(secretPayload)
      secretPayload = ""
    }
    onExited: function(code) {
      if (code === 0) {
        root.editingPassword = false
        root.passwordMessage = strings.t("panel.passwordSaved")
        if (!statusProc.running) statusProc.running = true
      } else {
        root.passwordMessage = strings.t("panel.passwordFailed")
      }
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "󰥔" // md-timer
    labelText: root.barLabel
    slotSize: Commons.Style.bar.iconCanvas + labelMetrics.width + Commons.Style.space(8)
    tooltipText: root.tooltipText
    onPressed: root.toggle()

    TextMetrics {
      id: labelMetrics
      font.family: button.fontFamily
      font.pixelSize: Commons.Style.bar.iconFont
      text: button.labelText
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(390))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight, Style.space(600))

    content: PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      implicitHeight: contentColumn.implicitHeight

      onCloseRequested: root.close()
      onMoveRequested: function(dx, dy) {
        if (dx === 0) return
        var scopes = ["day", "week", "all"]
        var index = scopes.indexOf(root.scope)
        root.setScope(scopes[Math.max(0, Math.min(scopes.length - 1, index + dx))])
      }
      onTabRequested: function(direction) { root.switchPanel(direction) }

      Column {
        id: contentColumn
        width: parent.width
        spacing: Style.space(10)

        // ---- Header -------------------------------------------------------
        Item {
          width: parent.width
          height: Math.max(headerIcon.implicitHeight, headerTotal.implicitHeight)

          Text {
            id: headerIcon
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: "󰥔"
            font.family: Style.font.icon
            font.pixelSize: Style.font.display
            color: root.foreground
          }

          Column {
            anchors.left: headerIcon.right
            anchors.leftMargin: Style.space(8)
            anchors.verticalCenter: parent.verticalCenter
            spacing: Style.space(2)

            Text {
              textFormat: Text.PlainText
              text: strings.t("panel.title")
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.bold: true
              color: root.foreground
            }
            Text {
              textFormat: Text.PlainText
              text: strings.t("panel.subtitle")
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              color: Qt.darker(root.foreground, 1.5)
            }
          }

          Text {
            id: headerTotal
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: duration(root.totalSeconds)
            font.family: root.fontFamily
            font.pixelSize: Style.font.heading
            font.bold: true
            color: Commons.Color.accent
          }
        }

        // ---- Scope tabs ---------------------------------------------------
        Row {
          width: parent.width
          spacing: Style.space(6)

          Button {
            text: strings.t("scope.day")
            selected: root.scope === "day"
            onClicked: root.setScope("day")
          }
          Button {
            text: strings.t("scope.week")
            selected: root.scope === "week"
            onClicked: root.setScope("week")
          }
          Button {
            text: strings.t("scope.all")
            selected: root.scope === "all"
            onClicked: root.setScope("all")
          }
        }

        // ---- Curfew card --------------------------------------------------
        Rectangle {
          width: parent.width
          implicitHeight: curfewColumn.implicitHeight + Style.space(12)
          radius: Style.cornerRadius
          color: root.surface
          border.width: 1
          border.color: Qt.darker(root.foreground, 3.2)

          Column {
            id: curfewColumn
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.margins: Style.space(8)
            spacing: Style.space(6)

            Row {
              spacing: Style.space(6)
              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: root.curfewActive ? "🔒" : "🔓"
                font.pixelSize: Style.font.body
              }
              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: strings.t("panel.curfewTitle") +
                  " " + String(startHour).padStart(2, "0") + ":00–" +
                  String(endHour).padStart(2, "0") + ":00"
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                color: root.foreground
              }
              Text {
                anchors.verticalCenter: parent.verticalCenter
                textFormat: Text.PlainText
                text: root.curfewLabel
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                color: root.curfewActive && !root.curfewOverride ? root.urgent : Commons.Color.accent
              }
            }

            Text {
              visible: root.unlockMessage !== ""
              textFormat: Text.PlainText
              text: root.unlockMessage
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              color: root.urgent
            }

            Row {
              visible: root.curfewActive && !root.curfewOverride && root.passwordConfigured
              spacing: Style.space(6)
              width: parent.width

              TextField {
                id: passwordField
                width: parent.width - unlockButton.implicitWidth - Style.space(6)
                password: true
                foreground: root.foreground
                placeholderText: strings.t("panel.passwordPlaceholder")
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                text: root.passwordText
                onTextChanged: root.passwordText = text
                onAccepted: root.submitPassword()
              }

              Button {
                id: unlockButton
                text: strings.t("panel.unlock")
                onClicked: root.submitPassword()
              }
            }

            Text {
              visible: root.curfewActive && !root.curfewOverride && !root.passwordConfigured
              textFormat: Text.PlainText
              text: strings.t("panel.noPassword")
              wrapMode: Text.Wrap
              width: parent.width
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              color: root.urgent
            }

            // Both editors are behind a password gate. The edit fields stay
            // hidden until verify-password succeeds.
            Column {
              visible: root.gateAction !== ""
              width: parent.width
              spacing: Style.space(6)

              Text {
                textFormat: Text.PlainText
                text: strings.t("panel.gatePrompt")
                width: parent.width
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                color: Qt.darker(root.foreground, 1.5)
              }

              TextField {
                id: gateField
                width: parent.width
                password: true
                foreground: root.foreground
                placeholderText: strings.t("panel.passwordPlaceholder")
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                text: root.gatePasswordText
                onTextChanged: root.gatePasswordText = text
                onAccepted: root.submitGate()
                onVisibleChanged: if (visible) Qt.callLater(forceActiveFocus)
              }

              Row {
                spacing: Style.space(6)

                Button {
                  text: strings.t("panel.confirm")
                  onClicked: root.submitGate()
                }

                Button {
                  text: strings.t("panel.cancel")
                  onClicked: root.cancelGate()
                }
              }

              Text {
                visible: root.gateMessage !== ""
                textFormat: Text.PlainText
                text: root.gateMessage
                width: parent.width
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                color: root.urgent
              }
            }

            Button {
              text: root.passwordConfigured
                ? strings.t("panel.changePassword")
                : strings.t("panel.setPassword")
              bordered: true
              onClicked: root.openGate("password")
            }

            Column {
              visible: root.editingPassword && root.gateAction === ""
              width: parent.width
              spacing: Style.space(6)

              TextField {
                width: parent.width
                password: true
                foreground: root.foreground
                placeholderText: strings.t("panel.newPassword")
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                text: root.newPasswordText
                onTextChanged: root.newPasswordText = text
              }

              TextField {
                width: parent.width
                password: true
                foreground: root.foreground
                placeholderText: strings.t("panel.repeatPassword")
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                text: root.repeatPasswordText
                onTextChanged: root.repeatPasswordText = text
                onAccepted: root.submitPasswordSetup()
              }

              Text {
                visible: root.passwordMessage !== ""
                textFormat: Text.PlainText
                text: root.passwordMessage
                width: parent.width
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                color: root.urgent
              }

              Button {
                text: strings.t("panel.savePassword")
                onClicked: root.submitPasswordSetup()
              }
            }

            // Parent-only schedule editor. The hours are not written until
            // the backend verifies the same password used for overrides.
            Button {
              visible: root.passwordConfigured
              text: strings.t("panel.editSchedule")
              bordered: true
              onClicked: root.openGate("schedule")
            }

            Column {
              visible: root.editingSchedule && root.gateAction === ""
              width: parent.width
              spacing: Style.space(6)

              Row {
                spacing: Style.space(6)

                Text {
                  width: Style.space(46)
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  text: strings.t("panel.startHour")
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  color: Qt.darker(root.foreground, 1.5)
                }

                TextField {
                  width: Style.space(56)
                  foreground: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  validator: RegularExpressionValidator { regularExpression: /^\d{1,2}$/ }
                  text: root.startHourText
                  onTextChanged: root.startHourText = text
                  onAccepted: root.submitSchedule()
                }

                Text {
                  width: Style.space(46)
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  text: strings.t("panel.endHour")
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  color: Qt.darker(root.foreground, 1.5)
                }

                TextField {
                  width: Style.space(56)
                  foreground: root.foreground
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  validator: RegularExpressionValidator { regularExpression: /^\d{1,2}$/ }
                  text: root.endHourText
                  onTextChanged: root.endHourText = text
                  onAccepted: root.submitSchedule()
                }
              }

              Button {
                id: saveScheduleButton
                width: parent.width
                text: strings.t("panel.save")
                onClicked: root.submitSchedule()
              }

              Text {
                visible: root.settingsMessage !== ""
                textFormat: Text.PlainText
                text: root.settingsMessage
                width: parent.width
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                color: root.urgent
              }

              Text {
                textFormat: Text.PlainText
                text: strings.t("panel.hourHint")
                width: parent.width
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                color: Qt.darker(root.foreground, 1.7)
              }
            }
          }
        }

        // ---- App ranking --------------------------------------------------
        Text {
          textFormat: Text.PlainText
          text: strings.t("panel.ranking")
          font.family: root.fontFamily
          font.pixelSize: Style.font.body
          font.bold: true
          color: root.foreground
        }

        Column {
          width: parent.width
          spacing: Style.space(4)

          Repeater {
            model: root.apps

            delegate: Item {
              width: parent.width
              height: appRow.implicitHeight

              Row {
                id: appRow
                width: parent.width
                spacing: Style.space(6)

                Text {
                  id: rankLabel
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  text: String(index + 1).padStart(2, "0")
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  color: Qt.darker(root.foreground, 1.7)
                }

                Column {
                  width: parent.width - rankLabel.implicitWidth - timeLabel.implicitWidth - Style.space(12)
                  anchors.verticalCenter: parent.verticalCenter
                  spacing: Style.space(2)

                  Text {
                    id: nameLabel
                    textFormat: Text.PlainText
                    text: clean(modelData.name, 48)
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    color: root.foreground
                    elide: Text.ElideRight
                    width: parent.width
                  }

                  Rectangle {
                    width: parent.width
                    height: Math.max(2, Style.space(2))
                    radius: height / 2
                    color: Qt.darker(root.foreground, 3.5)
                    Rectangle {
                      width: parent.width * (root.totalSeconds > 0
                        ? Math.max(0.02, Number(modelData.seconds || 0) / Math.max(root.totalSeconds, Number(modelData.seconds || 0)))
                        : 0)
                      height: parent.height
                      radius: parent.radius
                      color: Commons.Color.accent
                    }
                  }
                }

                Text {
                  id: timeLabel
                  anchors.verticalCenter: parent.verticalCenter
                  textFormat: Text.PlainText
                  text: duration(modelData.seconds)
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.body
                  color: root.foreground
                }
              }
            }
          }

          Text {
            visible: root.apps.length === 0
            textFormat: Text.PlainText
            text: strings.t("panel.empty")
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            color: Qt.darker(root.foreground, 1.5)
          }
        }

        // ---- Footer -------------------------------------------------------
        Item {
          width: parent.width
          height: Math.max(updatedLabel.implicitHeight, refreshButton.implicitHeight)

          Text {
            id: updatedLabel
            anchors.left: parent.left
            anchors.verticalCenter: parent.verticalCenter
            textFormat: Text.PlainText
            text: strings.t("panel.updated") + " " +
              Qt.formatTime(new Date(root.updatedAtMs), "HH:mm:ss")
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            color: Qt.darker(root.foreground, 1.7)
          }

          Button {
            id: refreshButton
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            text: "󰅗"
            onClicked: root.refresh()
          }
        }
      }
    }
  }
}
