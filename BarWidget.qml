import QtQuick
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

BarWidget {
  id: root
  moduleName: "bagobago.aueb-vpn"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  // Public state properties (also easy to preview with `omarchy agent look plugin --set`).
  property string vpnState: "disconnected"
  property string deviceName: ""
  property bool profileImported: false
  property bool configFileExists: true
  property bool busy: false
  property string busyAction: ""
  property bool popupOpen: false
  property int pollAttempts: 0

  readonly property string configName: "aueb"
  readonly property bool isConnected: vpnState === "connected"
  readonly property bool isActiveSession: vpnState === "connected" || vpnState === "connecting" || vpnState === "paused"
  readonly property string helperPath: decodeURIComponent(String(Qt.resolvedUrl("vpn-toggle.sh")).replace(/^file:\/\//, ""))
  readonly property string shellQuotedHelper: "'" + helperPath.replace(/'/g, "'\\''") + "'"

  readonly property string statusLabel: {
    if (busy && busyAction === "connect") return strings.t("status.connecting")
    if (busy && busyAction === "disconnect") return strings.t("status.disconnecting")
    if (vpnState === "connected") {
      return deviceName !== "" ? strings.t("status.connectedDevice").arg(deviceName) : strings.t("status.connected")
    }
    if (vpnState === "connecting") return strings.t("status.connecting")
    if (vpnState === "paused") return strings.t("status.paused")
    if (vpnState === "unavailable") return strings.t("status.unavailable")
    return strings.t("status.disconnected")
  }

  readonly property string barTooltip: {
    if (busy && busyAction === "connect") return strings.t("tooltip.connecting")
    if (busy && busyAction === "disconnect") return strings.t("tooltip.disconnecting")
    if (vpnState === "connected") {
      return deviceName !== "" ? strings.t("tooltip.connectedDevice").arg(deviceName) : strings.t("tooltip.connected")
    }
    if (vpnState === "connecting") return strings.t("tooltip.connecting")
    if (vpnState === "paused") return strings.t("tooltip.paused")
    if (vpnState === "unavailable") return strings.t("tooltip.unavailable")
    return strings.t("tooltip.disconnected")
  }

  // Nerd Font Material Design glyphs:
  //   \u{F099D} md-shield_lock (connected)
  //   \u{F0483} md-shield_half_full (connecting)
  //   \u{F099E} md-shield_off (disconnected)
  readonly property string iconGlyph: {
    if (vpnState === "connected") return "\u{F099D}"
    if (vpnState === "connecting" || busy) return "\u{F0483}"
    return "\u{F099E}"
  }

  function close() {
    popupOpen = false
  }

  function sanitizeDevice(raw) {
    var s = String(raw || "")
    return /^[a-zA-Z0-9_.:-]{1,32}$/.test(s) ? s : ""
  }

  function applyStatusOutput(rawText) {
    var text = String(rawText || "").trim()
    if (!text) return
    try {
      var data = JSON.parse(text)
      var nextState = String(data.state || "disconnected")
      if (nextState !== "connected" && nextState !== "connecting" && nextState !== "paused"
          && nextState !== "disconnected" && nextState !== "unavailable") {
        nextState = "disconnected"
      }
      root.vpnState = nextState
      root.deviceName = root.sanitizeDevice(data.device)
      root.profileImported = Boolean(data.imported)
      root.configFileExists = Boolean(data.configExists)

      if (root.busyAction === "connect" && root.vpnState === "connected") {
        root.busy = false
        root.busyAction = ""
        pollTimer.stop()
      }
    } catch (e) {
      root.vpnState = "unavailable"
      root.deviceName = ""
    }
  }

  function refreshStatus() {
    if (!statusProcess.running) {
      statusProcess.running = true
    }
  }

  function startConnect() {
    if (disconnectProcess.running) return
    root.busy = true
    root.busyAction = "connect"
    root.pollAttempts = 0
    if (root.bar) {
      root.bar.run("omarchy-launch-floating-terminal-with-presentation " + root.shellQuotedHelper + " connect")
    }
    pollTimer.restart()
  }

  function startDisconnect() {
    if (disconnectProcess.running) return
    pollTimer.stop()
    root.busy = true
    root.busyAction = "disconnect"
    disconnectProcess.running = true
  }

  function startReimport() {
    if (root.bar) {
      root.bar.run("omarchy-launch-floating-terminal-with-presentation " + root.shellQuotedHelper + " reimport")
    }
    root.pollAttempts = 0
    root.busyAction = ""
    pollTimer.restart()
  }

  function toggleVpn() {
    if (root.isActiveSession) {
      root.startDisconnect()
    } else {
      root.startConnect()
    }
  }

  onPopupOpenChanged: {
    if (popupOpen) root.refreshStatus()
  }

  Component.onCompleted: {
    root.refreshStatus()
  }

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  Process {
    id: statusProcess
    command: [root.helperPath, "status"]
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.applyStatusOutput(text)
    }
    onExited: function(exitCode) {
      if (exitCode !== 0) {
        root.vpnState = "unavailable"
        root.deviceName = ""
      }
    }
  }

  Process {
    id: disconnectProcess
    command: [root.helperPath, "disconnect"]
    onExited: function() {
      root.busy = false
      root.busyAction = ""
      root.refreshStatus()
    }
  }

  // Runs only briefly while waiting for an interactive connect/re-import terminal to finish.
  Timer {
    id: pollTimer
    interval: 2000
    repeat: true
    onTriggered: {
      root.pollAttempts++
      root.refreshStatus()
      if (root.pollAttempts >= 30) {
        pollTimer.stop()
        if (root.busyAction === "connect") {
          root.busy = false
          root.busyAction = ""
        }
      }
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: root.iconGlyph
    active: root.isConnected
    activeColor: Commons.Color.accent
    dimmed: !root.isConnected && !root.busy && root.vpnState !== "connecting"
    tooltipText: root.barTooltip
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.RightButton) {
        root.popupOpen = !root.popupOpen
      } else if (mouseButton === Qt.MiddleButton) {
        root.refreshStatus()
      } else {
        root.toggleVpn()
      }
    }
  }

  PopupCard {
    id: popup
    anchorItem: root
    bar: root.bar
    owner: root
    open: root.popupOpen
    contentWidth: popup.fittedContentWidth(Math.max(Style.space(300), actionsRow.implicitWidth + popup.padding * 2 + Style.space(8)))
    contentHeight: popup.fittedContentHeight(contentColumn.implicitHeight)

    Column {
      id: contentColumn
      width: parent.width
      spacing: Style.space(10)

      Column {
        width: parent.width
        spacing: Style.space(2)

        Row {
          width: parent.width
          spacing: Style.space(8)

          Text {
            textFormat: Text.PlainText
            text: root.iconGlyph
            color: root.isConnected ? Commons.Color.accent : Commons.Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.heading
            anchors.verticalCenter: parent.verticalCenter
          }

          Text {
            textFormat: Text.PlainText
            text: strings.t("title")
            color: Commons.Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.subtitle
            font.bold: true
            anchors.verticalCenter: parent.verticalCenter
          }
        }

        Text {
          textFormat: Text.PlainText
          text: root.statusLabel
          color: root.isConnected ? Commons.Color.accent : Commons.Color.popups.text
          opacity: root.isConnected ? 1 : 0.78
          font.family: Style.font.family
          font.pixelSize: Style.font.body
        }
      }

      PanelSeparator {
        width: parent.width
      }

      Column {
        width: parent.width
        spacing: Style.space(4)

        Row {
          width: parent.width
          spacing: Style.space(8)

          Text {
            textFormat: Text.PlainText
            text: strings.t("detail.configFile")
            color: Commons.Color.popups.text
            opacity: 0.7
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            width: Style.space(84)
          }

          Text {
            textFormat: Text.PlainText
            text: root.configFileExists ? strings.t("detail.configFound") : strings.t("detail.configMissing")
            color: root.configFileExists ? Commons.Color.popups.text : Commons.Color.urgent
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }
        }

        Row {
          width: parent.width
          spacing: Style.space(8)

          Text {
            textFormat: Text.PlainText
            text: strings.t("detail.profile")
            color: Commons.Color.popups.text
            opacity: 0.7
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
            width: Style.space(84)
          }

          Text {
            textFormat: Text.PlainText
            text: root.profileImported ? strings.t("detail.profileImported").arg(root.configName) : strings.t("detail.profileNotImported")
            color: Commons.Color.popups.text
            font.family: Style.font.family
            font.pixelSize: Style.font.caption
          }
        }
      }

      Row {
        id: actionsRow
        width: parent.width
        spacing: Style.space(6)

        Button {
          text: root.isActiveSession ? strings.t("action.disconnect") : strings.t("action.connect")
          foreground: Commons.Color.popups.text
          bordered: true
          active: root.isConnected
          onClicked: {
            root.close()
            root.toggleVpn()
          }
        }

        Button {
          text: strings.t("action.reimport")
          foreground: Commons.Color.popups.text
          bordered: true
          onClicked: {
            root.close()
            root.startReimport()
          }
        }

        Button {
          text: strings.t("action.refresh")
          foreground: Commons.Color.popups.text
          bordered: true
          onClicked: root.refreshStatus()
        }
      }
    }
  }
}
