import QtQuick
import QtQuick.Layouts
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

Panel {
  id: root
  readonly property var panelRoot: root
  moduleName: "io.github.layolayo.omantigravity"
  ipcTarget: "omantigravity"
  manageIpc: false

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  // ── Live State ──────────────────────────────────────────────────────────────
  property var agyRecord: null
  property var latencyData: null
  property var notifiedAlerts: ({})
  property var exactResetMap: ({})
  property double nowMs: Date.now()
  property double lastNotificationTimestamp: 0
  property bool isStartingUp: true
  property string agyParsedKey: ""

  // ── Settings ────────────────────────────────────────────────────────────────
  property string barMetric: "lowest"
  property string barIcon: "λ"
  property bool showPercentageInBar: true
  property int alertThresholdPct: 20
  property int latencyPollSec: 60
  property bool enableNotifications: true
  property bool enableNetworkHealth: false

  // ── Computed Status ─────────────────────────────────────────────────────────
  readonly property var activeAlerts: Model.findAlerts(root.agyRecord, root.alertThresholdPct)
  readonly property bool hasAlerts: activeAlerts.length > 0

  readonly property bool hasCapacityError: {
    var lat = root.latencyData
    if (!lat || !lat.recent_errors) return false
    var nowSec = root.nowMs / 1000
    for (var i = 0; i < lat.recent_errors.length; i++) {
      var err = lat.recent_errors[i]
      if (err.is_capacity_error) {
        if (err.is_recent !== undefined) {
          if (err.is_recent) return true
        } else {
          var errTs = err.timestamp || 0
          if (errTs > 0 && (nowSec - errTs) <= 300) return true
        }
      }
    }
    return false
  }

  readonly property bool isHighLatency: {
    var lat = root.latencyData
    if (!lat) return false
    return (lat.average_turn_sec !== null && lat.average_turn_sec !== undefined && lat.average_turn_sec > 15)
      || (lat.health === "degraded" && !root.hasCapacityError)
  }

  readonly property bool isSlowLatency: {
    var lat = root.latencyData
    if (!lat) return false
    return (lat.average_turn_sec !== null && lat.average_turn_sec !== undefined && lat.average_turn_sec > 8)
      || lat.health === "slow"
  }

  readonly property bool isApiDegraded: isHighLatency || isSlowLatency || hasCapacityError

  // ── Theme / Palette ─────────────────────────────────────────────────────────
  readonly property color fg: root.bar ? root.bar.foreground : Commons.Color.foreground
  readonly property color dim: Qt.darker(fg, 1.45)
  readonly property color subtle: Qt.rgba(fg.r, fg.g, fg.b, 0.08)
  readonly property color borderCol: Qt.rgba(fg.r, fg.g, fg.b, 0.12)
  readonly property color urgent: root.bar ? root.bar.urgent : Commons.Color.urgent
  readonly property color warning: "#e5a50a"
  readonly property color track: Style.selectedFillFor(fg, Commons.Color.accent)
  readonly property string fontFamily: root.bar ? root.bar.fontFamily : Style.font.family

  // ── Paths & Trusted Environments ────────────────────────────────────────────
  readonly property string homeDir: Quickshell.env("HOME") || ""
  readonly property string stateHome: Quickshell.env("XDG_STATE_HOME") || (homeDir + "/.local/state")
  readonly property int maxPayloadChars: 32768

  readonly property string python3Bin: "/usr/bin/python3"
  readonly property string notifySendBin: "/usr/bin/notify-send"
  readonly property string omarchyBin: "/usr/bin/omarchy"
  readonly property string trustedSystemPath: "/usr/share/omarchy/bin:/usr/local/sbin:/usr/local/bin:/usr/bin"

  readonly property var sessionEnv: ({
    "HOME": homeDir,
    "XDG_RUNTIME_DIR": Quickshell.env("XDG_RUNTIME_DIR") || "",
    "WAYLAND_DISPLAY": Quickshell.env("WAYLAND_DISPLAY") || "",
    "DBUS_SESSION_BUS_ADDRESS": Quickshell.env("DBUS_SESSION_BUS_ADDRESS") || ""
  })
  readonly property var pythonEnv: ({ "HOME": homeDir, "XDG_STATE_HOME": stateHome })
  readonly property var omarchyEnv: Object.assign({}, sessionEnv, {
    "OMARCHY_PATH": Quickshell.env("OMARCHY_PATH") || "",
    "USER": Quickshell.env("USER") || "",
    "PATH": trustedSystemPath
  })

  // ── Helpers & Actions ───────────────────────────────────────────────────────
  function setting(name, fallback) {
    var value = settings ? settings[name] : undefined
    return value === undefined || value === null ? fallback : value
  }

  function applySettings() {
    barMetric = String(setting("barMetric", "lowest")).slice(0, 32)
    barIcon = String(setting("barIcon", "λ")).slice(0, 8)
    showPercentageInBar = Boolean(setting("showPercentageInBar", true))
    alertThresholdPct = Math.max(5, Math.min(50, Number(setting("alertThresholdPct", 20)) || 20))
    latencyPollSec = Math.max(15, Math.min(600, Number(setting("latencyPollSec", 60)) || 60))
    latencyTimer.interval = latencyPollSec * 1000
    enableNotifications = Boolean(setting("enableNotifications", true))
    enableNetworkHealth = Boolean(setting("enableNetworkHealth", false))
  }

  function persistSettings(values) {
    var entry = { id: root.moduleName }
    for (var existing in root.settings) {
      if (existing !== "id") entry[existing] = root.settings[existing]
    }
    for (var key in values) {
      entry[key] = values[key]
    }
    root.settings = entry
    if (root.hostWidget && "settings" in root.hostWidget) {
      root.hostWidget.settings = entry
    }
    if (root.bar && root.bar.shell && typeof root.bar.shell.updateEntryInline === "function") {
      root.bar.shell.updateEntryInline(root.moduleName, entry)
    } else if (!saveConfigProc.running) {
      var keys = Object.keys(values)
      if (keys.length > 0) {
        var k = keys[0]
        var val = values[k]
        var isJson = (typeof val === "number" || typeof val === "boolean")
        saveConfigProc.command = isJson
          ? [root.omarchyBin, "bar", "set", root.moduleName, k, String(val), "--json"]
          : [root.omarchyBin, "bar", "set", root.moduleName, k, String(val)]
        saveConfigProc.running = true
      }
    }
  }

  function setBarMetric(metric) {
    if (!metric) return
    root.barMetric = metric
    persistSettings({ barMetric: metric })
  }

  function setAlertThreshold(thresh) {
    root.alertThresholdPct = thresh
    persistSettings({ alertThresholdPct: thresh })
    checkAndNotify()
  }

  function toggleNotifications() {
    root.enableNotifications = !root.enableNotifications
    persistSettings({ enableNotifications: root.enableNotifications })
  }

  function toggleNetworkHealth() {
    root.enableNetworkHealth = !root.enableNetworkHealth
    persistSettings({ enableNetworkHealth: root.enableNetworkHealth })
    refreshLatency()
  }

  function isExactReset(limitId) {
    return !!exactResetMap[limitId]
  }

  function toggleResetFormat(limitId) {
    var updated = Object.assign({}, exactResetMap)
    updated[limitId] = !updated[limitId]
    exactResetMap = updated
  }

  function pathFromUrl(url) {
    var value = String(url || "")
    if (value.indexOf("file://") === 0) return decodeURIComponent(value.substring(7))
    return value
  }

  function refreshUsage() {
    if (usageProc.running) return
    var scriptPath = pathFromUrl(Qt.resolvedUrl("scripts/read_usage.py"))
    usageProc.command = [root.python3Bin, scriptPath]
    usageProc.running = true
  }

  function refreshLatency() {
    if (latencyProc.running) return
    var scriptPath = pathFromUrl(Qt.resolvedUrl("scripts/check_latency.py"))
    var args = [root.python3Bin, scriptPath, "--json"]
    if (root.enableNetworkHealth) args.push("--network")
    latencyProc.command = args
    latencyProc.running = true
  }

  function refreshAll() {
    root.nowMs = Date.now()
    refreshUsage()
    refreshLatency()
    if (!omarchyUsageProc.running) {
      var omarchyPath = Quickshell.env("OMARCHY_PATH") || "/usr/share/omarchy"
      omarchyUsageProc.command = [omarchyPath + "/bin/omarchy-agent-usage-update", "agy"]
      omarchyUsageProc.running = true
    }
  }

  function seedHistoricalAlerts() {
    var updated = Object.assign({}, root.notifiedAlerts)
    for (var i = 0; i < root.activeAlerts.length; i++) {
      updated[root.activeAlerts[i].id + "_" + root.alertThresholdPct] = true
    }
    var lat = root.latencyData
    var errs = lat && lat.recent_errors ? lat.recent_errors : []
    for (var j = 0; j < errs.length; j++) {
      if (errs[j].is_capacity_error) updated["capacity_" + errs[j].time] = true
    }
    if (root.isHighLatency) updated["latency_high"] = true
    root.notifiedAlerts = updated
    root.lastNotificationTimestamp = Date.now()
  }

  function checkAndNotify() {
    if (root.isStartingUp || !root.enableNotifications) return

    var activeKeys = {}
    for (var i = 0; i < root.activeAlerts.length; i++) {
      activeKeys[root.activeAlerts[i].id + "_" + root.alertThresholdPct] = true
    }
    var pruned = {}
    for (var existingKey in root.notifiedAlerts) {
      if (activeKeys[existingKey] || existingKey.indexOf("capacity_") === 0 || existingKey === "latency_high") {
        pruned[existingKey] = true
      }
    }
    root.notifiedAlerts = pruned

    var now = Date.now()
    if (now - root.lastNotificationTimestamp < 30000) return

    var updated = Object.assign({}, root.notifiedAlerts)
    var sent = false

    if (root.hasCapacityError && !sent) {
      var lat = root.latencyData
      var errs = lat && lat.recent_errors ? lat.recent_errors : []
      for (var j = errs.length - 1; j >= 0; j--) {
        if (errs[j].is_capacity_error && errs[j].is_recent) {
          var capKey = "capacity_" + errs[j].time
          if (!updated[capKey]) {
            for (var k = 0; k < errs.length; k++) updated["capacity_" + errs[k].time] = true
            notifyProc.command = [
              root.notifySendBin, "-a", "Antigravity", "-u", "critical", "-i", "dialog-warning",
              "Antigravity: Server Capacity Alert",
              "Google's AI model servers are currently at capacity. Requests may pause while retrying."
            ]
            notifyProc.running = true
            sent = true
            break
          }
        }
      }
    }

    if (root.hasAlerts && !sent && root.activeAlerts.length > 0) {
      var lowest = root.activeAlerts[0]
      for (var m = 1; m < root.activeAlerts.length; m++) {
        if (root.activeAlerts[m].pct < lowest.pct) lowest = root.activeAlerts[m]
      }
      var qKey = lowest.id + "_" + root.alertThresholdPct
      if (!updated[qKey]) {
        updated[qKey] = true
        notifyProc.command = [
          root.notifySendBin, "-a", "Antigravity", "-u", "critical", "-i", "dialog-warning",
          "Antigravity: Quota Limit Alert",
          String(lowest.title).slice(0, 40) + " reached " + lowest.pct + "% remaining."
        ]
        notifyProc.running = true
        sent = true
      }
    }

    if (root.isHighLatency && !sent) {
      var latObj = root.latencyData
      if (latObj && latObj.average_turn_sec && latObj.average_turn_sec > 20 && !updated["latency_high"]) {
        updated["latency_high"] = true
        notifyProc.command = [
          root.notifySendBin, "-a", "Antigravity", "-u", "normal", "-i", "dialog-warning",
          "Antigravity: High Latency Alert",
          "API response time is currently " + latObj.average_turn_sec + "s per turn."
        ]
        notifyProc.running = true
        sent = true
      }
    } else if (!root.isHighLatency && updated["latency_high"]) {
      delete updated["latency_high"]
    }

    if (sent) root.lastNotificationTimestamp = now
    root.notifiedAlerts = updated
  }

  function triggerPress(b) {
    if (b === Qt.MiddleButton || b === Qt.RightButton) {
      refreshAll()
      return
    }
    if (opened) close()
    else {
      open()
      root.nowMs = Date.now()
      refreshUsage()
      refreshLatency()
    }
  }

  function state() {
    return JSON.stringify({ agy: root.agyRecord, latency: root.latencyData })
  }

  visible: true
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  Component.onCompleted: {
    applySettings()
    refreshUsage()
    refreshLatency()
  }

  onSettingsChanged: applySettings()

  onOpenedChanged: {
    if (opened) {
      root.nowMs = Date.now()
      refreshUsage()
      refreshLatency()
    }
  }

  // ── Timers ──────────────────────────────────────────────────────────────────
  Timer {
    id: startupGraceTimer
    interval: 5000
    running: true
    repeat: false
    onTriggered: root.isStartingUp = false
  }

  Timer {
    id: latencyTimer
    interval: root.latencyPollSec * 1000
    running: true
    repeat: true
    onTriggered: {
      root.nowMs = Date.now()
      root.refreshUsage()
      root.refreshLatency()
    }
  }

  Timer {
    id: countdownTimer
    interval: 30000
    running: root.opened
    repeat: true
    onTriggered: root.nowMs = Date.now()
  }

  Timer {
    id: usageWatchdog
    interval: 10000
    running: usageProc.running
    repeat: false
    onTriggered: {
      if (usageProc.running) usageProc.running = false
    }
  }

  Timer {
    id: latencyWatchdog
    interval: 15000
    running: latencyProc.running
    repeat: false
    onTriggered: {
      if (latencyProc.running) latencyProc.running = false
    }
  }

  // ── Processes ───────────────────────────────────────────────────────────────
  Process {
    id: usageProc
    clearEnvironment: true
    environment: root.pythonEnv
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (raw.length === 0 || raw.length > root.maxPayloadChars || raw.indexOf("{") !== 0) return
        if (root.agyRecord && raw === root.agyParsedKey) return
        var parsed = Model.parseAgyRecord(raw)
        if (parsed) {
          root.agyRecord = parsed
          root.agyParsedKey = raw
          root.nowMs = Date.now()
          if (root.isStartingUp) root.seedHistoricalAlerts()
          else root.checkAndNotify()
        }
      }
    }
  }

  Process {
    id: latencyProc
    clearEnvironment: true
    environment: root.pythonEnv
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        var raw = String(text || "").trim()
        if (raw.length > 0 && raw.length <= root.maxPayloadChars && raw.indexOf("{") === 0) {
          try {
            root.latencyData = JSON.parse(raw)
            if (root.isStartingUp) root.seedHistoricalAlerts()
            else root.checkAndNotify()
          } catch (e) {}
        }
      }
    }
  }

  Process {
    id: omarchyUsageProc
    clearEnvironment: true
    environment: root.omarchyEnv
    onExited: root.refreshUsage()
  }

  Process {
    id: saveConfigProc
    clearEnvironment: true
    environment: root.omarchyEnv
  }

  Process {
    id: notifyProc
    clearEnvironment: true
    environment: root.sessionEnv
  }

  // ── IPC Handler ─────────────────────────────────────────────────────────────
  IpcHandler {
    target: "omantigravity"
    function refresh() { root.refreshAll() }
    function open() { root.open() }
    function close() { root.close() }
    function toggle() { root.opened ? root.close() : root.open() }
    function state() { return root.state() }
  }

  // ── Bar Button ──────────────────────────────────────────────────────────────
  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: {
      var prefix = ""
      if (root.hasCapacityError) prefix = "󰒋 "
      else if (root.hasAlerts) prefix = "󰔚 "
      else if (root.isHighLatency || root.isSlowLatency) prefix = "󰓅 "
      return prefix + Model.formatBarText(root.agyRecord, root.showPercentageInBar, root.barIcon, root.barMetric)
    }
    fixedWidth: -1
    active: root.hasAlerts || root.hasCapacityError || root.isHighLatency || root.isSlowLatency
    useActiveColor: true
    activeColor: (root.hasCapacityError || root.hasAlerts || root.isHighLatency)
      ? root.urgent
      : (root.isSlowLatency ? root.warning : root.fg)
    tooltipText: {
      var lines = []
      var qHeader = root.hasAlerts
        ? "📊 Quota (⚠️ LOW ≤" + root.alertThresholdPct + "%):"
        : "📊 Quota (Omarchy Native):"
      lines.push(qHeader)
      if (root.agyRecord && root.agyRecord.limits.length > 0) {
        for (var i = 0; i < root.agyRecord.limits.length; i++) {
          var lim = root.agyRecord.limits[i]
          var cd = Model.formatCountdown(lim.resetsAt, root.nowMs)
          lines.push("   • " + lim.title + ": " + lim.remainingPct + "%" + (cd ? " (" + cd + ")" : ""))
        }
        var t = root.agyRecord.today
        if (t && (t.prompts > 0 || t.totalTokens > 0)) {
          lines.push("   • Today: " + t.prompts + " prompts · " + Model.formatCompactTokens(t.totalTokens) + " tokens")
        }
      } else {
        lines.push("   Waiting for Omarchy agy.json...")
      }

      lines.push(root.hasCapacityError
        ? "🏢 Capacity: 🛑 At Capacity (Google servers full)"
        : "🏢 Capacity: 🟢 Available")

      var lat = root.latencyData
      if (lat) {
        var details = []
        if (lat.average_turn_sec !== null && lat.average_turn_sec !== undefined) details.push(lat.average_turn_sec + "s turn")
        if (root.enableNetworkHealth && lat.network && lat.network.ping_ms !== null && lat.network.ping_ms !== undefined) {
          details.push("ping " + lat.network.ping_ms + "ms")
        }
        var detailStr = details.length > 0 ? " (" + details.join(" · ") + ")" : ""
        if (root.isHighLatency) lines.push("⚡ Latency: 🛑 High" + detailStr)
        else if (root.isSlowLatency) lines.push("⚡ Latency: 🟡 Slow" + detailStr)
        else lines.push("⚡ Latency: 🟢 Fast" + detailStr)
      }
      return lines.join("\n")
    }
    onPressed: function(b) { root.triggerPress(b) }
  }

  // ── Panel Overlay ───────────────────────────────────────────────────────────
  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: keyCatcher
    contentWidth: panel.fittedContentWidth(Style.space(420))
    contentHeight: panel.fittedContentHeight(contentColumn.implicitHeight)

    PanelKeyCatcher {
      id: keyCatcher
      anchors.fill: parent
      onCloseRequested: root.close()
      Keys.onPressed: function(event) {
        if (event.key === Qt.Key_R) {
          root.refreshAll()
          event.accepted = true
        }
      }

      ColumnLayout {
        id: contentColumn
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        spacing: Style.space(8)

        // ── Hero Header ────────────────────────────────────────────────────
        PanelHero {
          Layout.fillWidth: true
          title: strings.t("title")
          meta: {
            var top = root.agyRecord && root.agyRecord.today ? root.agyRecord.today.topModel : ""
            return top ? top : strings.t("subtitle.default")
          }
          foreground: root.hasAlerts ? root.urgent : root.fg
          fontFamily: root.fontFamily
          iconOpacity: 1.0
          iconComponent: Component {
            Text {
              anchors.centerIn: parent
              textFormat: Text.PlainText
              text: root.hasAlerts ? "󰀨" : root.barIcon
              color: root.hasAlerts ? root.urgent : root.fg
              font.pixelSize: Style.font.display
              font.family: root.fontFamily
              font.bold: true
            }
          }
          trailingControl: Component {
            Rectangle {
              width: implicitWidth
              height: Style.space(24)
              implicitWidth: notifRow.implicitWidth + Style.space(14)
              implicitHeight: Style.space(24)
              radius: Style.cornerRadius
              color: panelRoot.enableNotifications
                ? Qt.rgba(panelRoot.fg.r, panelRoot.fg.g, panelRoot.fg.b, 0.16)
                : Qt.rgba(panelRoot.fg.r, panelRoot.fg.g, panelRoot.fg.b, 0.04)
              border.width: 1
              border.color: panelRoot.enableNotifications
                ? panelRoot.fg
                : Qt.rgba(panelRoot.fg.r, panelRoot.fg.g, panelRoot.fg.b, 0.14)

              RowLayout {
                id: notifRow
                anchors.centerIn: parent
                spacing: Style.space(4)

                Text {
                  textFormat: Text.PlainText
                  text: panelRoot.enableNotifications ? "󰂚" : "󰂛"
                  color: panelRoot.enableNotifications ? panelRoot.fg : panelRoot.dim
                  font.family: panelRoot.fontFamily
                  font.pixelSize: Style.font.caption
                }

                Text {
                  textFormat: Text.PlainText
                  text: panelRoot.enableNotifications ? strings.t("notify.on") : strings.t("notify.off")
                  color: panelRoot.enableNotifications ? panelRoot.fg : panelRoot.dim
                  font.family: panelRoot.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: panelRoot.enableNotifications
                }
              }

              MouseArea {
                id: notifMouse
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                hoverEnabled: true
                onClicked: panelRoot.toggleNotifications()
              }

              PanelToolTip {
                visible: notifMouse.containsMouse
                text: panelRoot.enableNotifications ? strings.t("notify.tooltip.on") : strings.t("notify.tooltip.off")
              }
            }
          }
        }

        PanelSeparator {
          Layout.fillWidth: true
          foreground: root.fg
        }

        // ── Low Quota Alert Banner ─────────────────────────────────────────
        BorderSurface {
          visible: root.hasAlerts
          Layout.fillWidth: true
          clip: true
          color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.12)
          borderSpec: Border.flat(root.urgent, 1)
          radius: Style.cornerRadius
          padding: Style.space(8)
          implicitHeight: alertBannerRow.implicitHeight + contentTopInset + contentBottomInset

          RowLayout {
            id: alertBannerRow
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Style.space(8)
            spacing: Style.space(8)

            Text {
              textFormat: Text.PlainText
              text: "󰀨"
              color: root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
            }

            Text {
              Layout.fillWidth: true
              Layout.minimumWidth: 0
              textFormat: Text.PlainText
              text: {
                var parts = []
                for (var i = 0; i < root.activeAlerts.length; i++) {
                  parts.push(root.activeAlerts[i].title + ": " + root.activeAlerts[i].pct + "%")
                }
                return strings.t("alert.banner").arg(parts.join(" · ")).arg(root.alertThresholdPct)
              }
              color: root.urgent
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
              wrapMode: Text.WordWrap
            }
          }
        }

        // ── Cloud Service Status Card ──────────────────────────────────────
        BorderSurface {
          Layout.fillWidth: true
          clip: true
          color: {
            if (root.hasCapacityError || root.isHighLatency) return Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.12)
            if (root.isSlowLatency) return Qt.rgba(root.warning.r, root.warning.g, root.warning.b, 0.10)
            return root.subtle
          }
          borderSpec: Border.flat(
            (root.hasCapacityError || root.isHighLatency) ? root.urgent : (root.isSlowLatency ? root.warning : root.borderCol),
            1
          )
          radius: Style.cornerRadius
          padding: Style.space(8)
          implicitHeight: latencyBody.implicitHeight + contentTopInset + contentBottomInset

          ColumnLayout {
            id: latencyBody
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Style.space(8)
            spacing: Style.space(6)

            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(6)

              Text {
                textFormat: Text.PlainText
                text: (root.isHighLatency || root.isSlowLatency) && !root.hasCapacityError ? "󰓅" : "󰒋"
                color: (root.hasCapacityError || root.isHighLatency) ? root.urgent : (root.isSlowLatency ? root.warning : root.fg)
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
              }

              Text {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                textFormat: Text.PlainText
                text: strings.t("cloud.title")
                color: root.fg
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
                elide: Text.ElideRight
              }

              Rectangle {
                id: capacityBadge
                readonly property color badgeCol: root.hasCapacityError ? root.urgent : root.fg
                height: Style.space(18)
                implicitWidth: capText.implicitWidth + Style.space(10)
                radius: Style.cornerRadius
                color: root.hasCapacityError
                  ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.22)
                  : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.10)
                border.width: 1
                border.color: badgeCol

                Text {
                  id: capText
                  anchors.centerIn: parent
                  textFormat: Text.PlainText
                  text: root.hasCapacityError ? strings.t("cloud.capacity.full") : strings.t("cloud.capacity.ok")
                  color: capacityBadge.badgeCol
                  font.family: root.fontFamily
                  font.pixelSize: 9
                  font.bold: true
                }
              }

              Rectangle {
                id: latencyBadge
                readonly property color latColor: root.isHighLatency ? root.urgent : (root.isSlowLatency ? root.warning : root.fg)
                height: Style.space(18)
                implicitWidth: latStatusText.implicitWidth + Style.space(10)
                radius: Style.cornerRadius
                color: root.isHighLatency
                  ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.22)
                  : (root.isSlowLatency ? Qt.rgba(root.warning.r, root.warning.g, root.warning.b, 0.22) : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.10))
                border.width: 1
                border.color: latColor

                Text {
                  id: latStatusText
                  anchors.centerIn: parent
                  textFormat: Text.PlainText
                  text: root.isHighLatency ? strings.t("cloud.latency.high") : (root.isSlowLatency ? strings.t("cloud.latency.slow") : strings.t("cloud.latency.fast"))
                  color: latencyBadge.latColor
                  font.family: root.fontFamily
                  font.pixelSize: 9
                  font.bold: true
                }
              }

              Rectangle {
                id: probeBadge
                height: Style.space(18)
                implicitWidth: probeText.implicitWidth + Style.space(10)
                radius: Style.cornerRadius
                color: root.enableNetworkHealth
                  ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.15)
                  : Qt.rgba(root.dim.r, root.dim.g, root.dim.b, 0.10)
                border.width: 1
                border.color: root.enableNetworkHealth ? root.fg : root.dim

                Text {
                  id: probeText
                  anchors.centerIn: parent
                  textFormat: Text.PlainText
                  text: root.enableNetworkHealth ? strings.t("cloud.probes.on") : strings.t("cloud.probes.off")
                  color: root.enableNetworkHealth ? root.fg : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: 9
                  font.bold: true
                }

                MouseArea {
                  id: probeMouse
                  anchors.fill: parent
                  cursorShape: Qt.PointingHandCursor
                  hoverEnabled: true
                  onClicked: root.toggleNetworkHealth()
                }

                PanelToolTip {
                  visible: probeMouse.containsMouse
                  text: root.enableNetworkHealth ? strings.t("cloud.probes.tooltip.on") : strings.t("cloud.probes.tooltip.off")
                }
              }
            }

            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(12)

              RowLayout {
                spacing: Style.space(4)
                Text {
                  textFormat: Text.PlainText
                  text: strings.t("cloud.ping")
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
                Text {
                  textFormat: Text.PlainText
                  text: {
                    if (!root.enableNetworkHealth) return strings.t("cloud.off")
                    var net = root.latencyData ? root.latencyData.network : null
                    return (net && net.ping_ms !== null && net.ping_ms !== undefined) ? (net.ping_ms + "ms") : "--"
                  }
                  color: root.enableNetworkHealth ? root.fg : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
              }

              RowLayout {
                spacing: Style.space(4)
                Text {
                  textFormat: Text.PlainText
                  text: strings.t("cloud.ttfb")
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
                Text {
                  textFormat: Text.PlainText
                  text: {
                    if (!root.enableNetworkHealth) return strings.t("cloud.off")
                    var net = root.latencyData ? root.latencyData.network : null
                    return (net && net.ttfb_ms !== null && net.ttfb_ms !== undefined) ? (net.ttfb_ms + "ms") : "--"
                  }
                  color: root.enableNetworkHealth ? root.fg : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
              }

              RowLayout {
                spacing: Style.space(4)
                Text {
                  textFormat: Text.PlainText
                  text: strings.t("cloud.avgTurn")
                  color: root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }
                Text {
                  textFormat: Text.PlainText
                  text: {
                    var lat = root.latencyData
                    return (lat && lat.average_turn_sec !== null && lat.average_turn_sec !== undefined) ? (lat.average_turn_sec + "s") : "--"
                  }
                  color: {
                    var lat = root.latencyData
                    if (lat && lat.average_turn_sec > 15) return root.urgent
                    if (lat && lat.average_turn_sec > 8) return root.warning
                    return root.fg
                  }
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: true
                }
              }

              Item { Layout.fillWidth: true }
            }

            Repeater {
              model: {
                var lat = root.latencyData
                if (!lat || !lat.recent_errors) return []
                var caps = []
                for (var i = 0; i < lat.recent_errors.length; i++) {
                  var e = lat.recent_errors[i]
                  if (e.is_capacity_error && e.is_recent) caps.push(e)
                }
                return caps.slice(-1)
              }

              delegate: Rectangle {
                required property var modelData
                Layout.fillWidth: true
                height: Style.space(24)
                radius: Style.cornerRadius
                color: Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.20)
                border.width: 1
                border.color: root.urgent

                RowLayout {
                  anchors.fill: parent
                  anchors.leftMargin: Style.space(8)
                  anchors.rightMargin: Style.space(8)
                  spacing: Style.space(6)

                  Text {
                    textFormat: Text.PlainText
                    text: "󰀨"
                    color: root.urgent
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.caption
                  }

                  Text {
                    Layout.fillWidth: true
                    Layout.minimumWidth: 0
                    textFormat: Text.PlainText
                    text: strings.t("cloud.serversFull").arg(String(modelData.time || ""))
                    color: root.urgent
                    font.family: root.fontFamily
                    font.pixelSize: 10
                    font.bold: true
                    elide: Text.ElideRight
                  }
                }
              }
            }
          }
        }

        // ── Bar Metric & Alert Threshold Controls ──────────────────────────
        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(6)

          Text {
            textFormat: Text.PlainText
            text: strings.t("bar.label")
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          Repeater {
            model: [
              { key: "lowest", label: strings.t("bar.lowest"), icon: "󰻌" },
              { key: "session", label: strings.t("bar.session"), icon: "󰅐" },
              { key: "weekly", label: strings.t("bar.weekly"), icon: "󰸗" }
            ]

            delegate: Rectangle {
              required property var modelData
              readonly property bool isSelected: root.barMetric === modelData.key
              height: Style.space(24)
              implicitWidth: chipRow.implicitWidth + Style.space(14)
              radius: Style.cornerRadius
              color: isSelected ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.20) : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.04)
              border.width: 1
              border.color: isSelected ? root.fg : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.14)

              RowLayout {
                id: chipRow
                anchors.centerIn: parent
                spacing: Style.space(4)

                Text {
                  textFormat: Text.PlainText
                  text: modelData.icon
                  color: isSelected ? root.fg : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                }

                Text {
                  textFormat: Text.PlainText
                  text: modelData.label
                  color: isSelected ? root.fg : root.dim
                  font.family: root.fontFamily
                  font.pixelSize: Style.font.caption
                  font.bold: isSelected
                }
              }

              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: root.setBarMetric(modelData.key)
              }
            }
          }

          Item { Layout.fillWidth: true }
        }

        RowLayout {
          Layout.fillWidth: true
          spacing: Style.space(6)

          Text {
            textFormat: Text.PlainText
            text: strings.t("alert.label")
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            font.bold: true
          }

          Repeater {
            model: [10, 15, 20, 25, 30]

            delegate: Rectangle {
              required property int modelData
              readonly property bool isSelected: root.alertThresholdPct === modelData
              height: Style.space(24)
              implicitWidth: threshText.implicitWidth + Style.space(12)
              radius: Style.cornerRadius
              color: isSelected ? Qt.rgba(root.urgent.r, root.urgent.g, root.urgent.b, 0.18) : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.04)
              border.width: 1
              border.color: isSelected ? root.urgent : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.14)

              Text {
                id: threshText
                anchors.centerIn: parent
                textFormat: Text.PlainText
                text: modelData + "%"
                color: isSelected ? root.urgent : root.dim
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: isSelected
              }

              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: root.setAlertThreshold(modelData)
              }
            }
          }

          Item { Layout.fillWidth: true }
        }

        // ── Omarchy-Fed Quota Card ─────────────────────────────────────────
        BorderSurface {
          Layout.fillWidth: true
          clip: true
          color: root.subtle
          borderSpec: Border.flat(root.borderCol, 1)
          radius: Style.cornerRadius
          padding: Style.space(8)
          implicitHeight: quotaBody.implicitHeight + contentTopInset + contentBottomInset

          ColumnLayout {
            id: quotaBody
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Style.space(8)
            spacing: Style.space(8)

            RowLayout {
              Layout.fillWidth: true
              spacing: Style.space(6)

              Text {
                textFormat: Text.PlainText
                text: "󰘧"
                color: root.fg
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
              }

              Text {
                Layout.fillWidth: true
                Layout.minimumWidth: 0
                textFormat: Text.PlainText
                text: strings.t("quota.title")
                color: root.fg
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                font.bold: true
                elide: Text.ElideRight
              }

              Text {
                visible: !!root.agyRecord && root.agyRecord.limitsStale
                textFormat: Text.PlainText
                text: strings.t("quota.stale")
                color: root.warning
                font.family: root.fontFamily
                font.pixelSize: Style.font.caption
                font.bold: true
              }
            }

            Text {
              visible: !root.agyRecord || root.agyRecord.limits.length === 0
              Layout.fillWidth: true
              Layout.minimumWidth: 0
              textFormat: Text.PlainText
              text: root.agyRecord && root.agyRecord.authHelpText ? root.agyRecord.authHelpText : strings.t("quota.empty")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              wrapMode: Text.WordWrap
            }

            Repeater {
              model: root.agyRecord ? root.agyRecord.limits : []

              delegate: Item {
                id: limitItem
                required property var modelData
                readonly property bool isBarActive: root.barMetric === modelData.id
                Layout.fillWidth: true
                implicitHeight: limitCol.implicitHeight + Style.space(4)

                MouseArea {
                  anchors.fill: parent
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.setBarMetric(modelData.id)
                }

                ColumnLayout {
                  id: limitCol
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.top: parent.top
                  spacing: Style.space(5)

                  RowLayout {
                    Layout.fillWidth: true
                    spacing: Style.space(6)

                    Text {
                      Layout.fillWidth: true
                      Layout.minimumWidth: 0
                      textFormat: Text.PlainText
                      text: modelData.label || modelData.title
                      color: root.fg
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      font.bold: true
                      elide: Text.ElideRight
                    }

                    Rectangle {
                      visible: limitItem.isBarActive
                      height: Style.space(16)
                      implicitWidth: pinText.implicitWidth + Style.space(8)
                      radius: Style.cornerRadius
                      color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.14)
                      border.width: 1
                      border.color: Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.25)

                      Text {
                        id: pinText
                        anchors.centerIn: parent
                        textFormat: Text.PlainText
                        text: "󰄬 " + strings.t("bar.pinned")
                        color: root.fg
                        font.family: root.fontFamily
                        font.pixelSize: 10
                        font.bold: true
                      }
                    }

                    Rectangle {
                      id: resetChip
                      readonly property bool isExact: root.isExactReset(modelData.id)
                      readonly property string displayText: Model.formatResetDisplay(modelData.resetsAt, isExact, root.nowMs)
                      visible: displayText !== ""
                      height: Style.space(20)
                      implicitWidth: resetRow.implicitWidth + Style.space(10)
                      radius: Style.cornerRadius
                      color: resetMouse.containsMouse
                        ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.14)
                        : (isExact ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.08) : "transparent")
                      border.width: 1
                      border.color: isExact
                        ? Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.28)
                        : Qt.rgba(root.fg.r, root.fg.g, root.fg.b, 0.10)

                      RowLayout {
                        id: resetRow
                        anchors.centerIn: parent
                        spacing: Style.space(3)

                        Text {
                          textFormat: Text.PlainText
                          text: resetChip.isExact ? "󰸗" : "󰅐"
                          color: resetChip.isExact ? root.fg : root.dim
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                        }

                        Text {
                          textFormat: Text.PlainText
                          text: resetChip.displayText
                          color: resetChip.isExact ? root.fg : root.dim
                          font.family: root.fontFamily
                          font.pixelSize: Style.font.caption
                          font.bold: resetChip.isExact
                        }
                      }

                      MouseArea {
                        id: resetMouse
                        anchors.fill: parent
                        cursorShape: Qt.PointingHandCursor
                        hoverEnabled: true
                        onClicked: function(mouse) {
                          mouse.accepted = true
                          root.toggleResetFormat(modelData.id)
                        }
                      }

                      PanelToolTip {
                        visible: resetMouse.containsMouse
                        text: resetChip.isExact ? strings.t("reset.tooltip.exact") : strings.t("reset.tooltip.countdown")
                      }
                    }

                    Text {
                      textFormat: Text.PlainText
                      text: modelData.remainingPct + "%"
                      color: Model.getStatusColor(modelData.remainingPct, root.fg, root.urgent, root.warning, root.alertThresholdPct)
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.caption
                      font.bold: true
                    }
                  }

                  Item {
                    Layout.fillWidth: true
                    Layout.topMargin: Style.space(2)
                    implicitHeight: Style.space(6)

                    Rectangle {
                      id: trackRect
                      anchors.fill: parent
                      radius: height / 2
                      color: root.track
                    }

                    Rectangle {
                      anchors.left: trackRect.left
                      anchors.verticalCenter: trackRect.verticalCenter
                      height: trackRect.height
                      radius: trackRect.radius
                      width: trackRect.width * modelData.remainingFraction
                      color: Model.getStatusColor(modelData.remainingPct, root.fg, root.urgent, root.warning, root.alertThresholdPct)

                      Behavior on width {
                        NumberAnimation {
                          duration: Style.duration(220)
                          easing.type: Easing.OutCubic
                        }
                      }
                    }
                  }
                }
              }
            }
          }
        }

        // ── Today's Activity (from Omarchy agy.json) ───────────────────────
        BorderSurface {
          visible: !!root.agyRecord
          Layout.fillWidth: true
          clip: true
          color: root.subtle
          borderSpec: Border.flat(root.borderCol, 1)
          radius: Style.cornerRadius
          padding: Style.space(8)
          implicitHeight: activityRow.implicitHeight + contentTopInset + contentBottomInset

          RowLayout {
            id: activityRow
            anchors.left: parent.left
            anchors.right: parent.right
            anchors.top: parent.top
            anchors.margins: Style.space(8)
            spacing: Style.space(12)

            Text {
              textFormat: Text.PlainText
              text: strings.t("activity.title")
              color: root.dim
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
            }

            Item { Layout.fillWidth: true }

            Text {
              textFormat: Text.PlainText
              text: (root.agyRecord ? root.agyRecord.today.prompts : 0) + " " + strings.t("activity.prompts")
              color: root.fg
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            Text {
              textFormat: Text.PlainText
              text: (root.agyRecord ? root.agyRecord.today.sessions : 0) + " " + strings.t("activity.sessions")
              color: root.fg
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
            }

            Text {
              textFormat: Text.PlainText
              text: Model.formatCompactTokens(root.agyRecord ? root.agyRecord.today.totalTokens : 0) + " " + strings.t("activity.tokens")
              color: root.fg
              font.family: root.fontFamily
              font.pixelSize: Style.font.caption
              font.bold: true
            }
          }
        }

        // ── Footer ─────────────────────────────────────────────────────────
        RowLayout {
          Layout.fillWidth: true
          Layout.topMargin: Style.space(2)
          Layout.bottomMargin: Style.space(4)

          Text {
            textFormat: Text.PlainText
            text: strings.t("footer.close") + "  ·  " + strings.t("footer.refresh")
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            opacity: 0.6
          }

          Item { Layout.fillWidth: true }

          Text {
            textFormat: Text.PlainText
            text: "omarchy · agy"
            color: root.dim
            font.family: root.fontFamily
            font.pixelSize: Style.font.caption
            opacity: 0.45
          }
        }
      }
    }
  }
}
