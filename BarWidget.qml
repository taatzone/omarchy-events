import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui
import "Model.js" as Model

// Events: birthdays, anniversaries, meetings and reminders. The bar shows a
// calendar icon, and the next event's name when it is today or tomorrow
// (in the urgent color on the day). Click for the list, soonest first, and a
// form to add one; each row has an × to delete it.
//
// Kept in $XDG_DATA_HOME/omarchy-events/events.json (by default
// ~/.local/share/...), shared by every bar on every monitor. When a calendar
// is connected (iCloud, Google Calendar, or any CalDAV server), bin/omarchy-events-caldav
// pushes every change to it, so the events and their alarms show up on the
// phone. Sync only goes online when an event was added, changed or deleted.
//
// Summon from a key: omarchy-shell io.github.taatzone.events toggle
BarWidget {
  id: root
  moduleName: "io.github.taatzone.events"
  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  readonly property string icon: "\u{F09D3}"
  readonly property var kindIcons: ({ birthday: "\u{F00EB}", anniversary: "\u{F07EB}", meeting: "\u{F0849}", reminder: "\u{F009E}" })
  readonly property var formatLocale: Qt.locale(Commons.I18n.formatLocale)

  readonly property string storePath: {
    var data = Quickshell.env("XDG_DATA_HOME") || ""
    if (data.charAt(0) !== "/") {
      var home = Quickshell.env("HOME") || ""
      if (home.charAt(0) !== "/") return ""
      data = home + "/.local/share"
    }
    return data + "/omarchy-events/events.json"
  }

  readonly property string helperPath: {
    var url = String(Qt.resolvedUrl("bin/omarchy-events-caldav"))
    return url.indexOf("file://") === 0 ? decodeURIComponent(url.slice(7)) : ""
  }

  // Today's date, moved on at midnight so "in 2 days" stays true.
  property var today: Model.localDay(new Date())
  readonly property var scheduled: Model.schedule(store.items, today)
  readonly property var upcoming: {
    for (var i = 0; i < scheduled.length; i++) if (!scheduled[i].past) return scheduled[i]
    return null
  }
  readonly property var soon: upcoming && upcoming.days <= 1 ? upcoming : null

  Timer {
    id: midnight
    running: true
    onTriggered: root.newDay()
  }

  function newDay() {
    var now = new Date()
    var next = new Date(now.getFullYear(), now.getMonth(), now.getDate() + 1, 0, 0, 5)
    root.today = Model.localDay(now)
    midnight.interval = Math.max(1000, next.getTime() - now.getTime())
    midnight.restart()
  }

  Component.onCompleted: newDay()

  Commons.Translations { id: strings; directory: Qt.resolvedUrl("i18n") }

  // ---- Panel contract
  property bool panelOpen: false
  readonly property bool opened: panelOpen
  property bool popoutSwitchClosing: false
  function open() { panelOpen = true }
  function close() { panelOpen = false }
  function toggle() { panelOpen ? close() : open() }
  function closeForPopoutSwitch() {
    popoutSwitchClosing = true
    close()
    Qt.callLater(function() { root.popoutSwitchClosing = false })
  }

  Commons.ShellIpc {
    target: "io.github.taatzone.events"
    function open(): void { root.open() }
    function close(): void { root.close() }
    function toggle(): void { root.toggle() }
    function sync(): void { root.requestSync() }
  }

  // ---- Store
  Store {
    id: store
    path: root.storePath
    onChangeSettled: function(token, saved) {
      if (token !== root.pendingToken) return
      root.pendingToken = ""
      root.addSettled(saved)
    }
    // Every read (start-up, a change from any bar, a hand edit) asks for a
    // sync; the script goes online only when something actually changed.
    onItemsChanged: syncSoon.restart()
  }

  property string pendingToken: ""
  signal addSettled(bool saved)

  // Returns "pending" (addSettled follows).
  function addEvent(input) {
    var now = Date.now()
    root.pendingToken = store.change(function(entries) { return Model.add(entries, input, now) })
    return "pending"
  }

  // ---- Calendar sync
  // { status: "unknown" | "unconfigured" | "ok" | "error", error, detail, calendar, server }
  property var sync: ({ status: "unknown" })
  property bool syncAgain: false

  function cleanField(value, max) {
    return typeof value === "string" ? value.replace(/[\u0000-\u001f\u007f]/g, " ").slice(0, max) : ""
  }

  function requestSync() {
    if (root.helperPath === "" || root.storePath === "") return
    if (syncer.running) { root.syncAgain = true; return }
    syncer.running = true
  }

  function syncDone(exitCode, output) {
    var line = String(output || "").trim().split("\n").pop().slice(0, 4000)
    var parsed = null
    try { parsed = JSON.parse(line) } catch (e) { parsed = null }
    if (exitCode !== 0 || !parsed || typeof parsed !== "object") {
      root.sync = { status: "error", error: "helper", detail: "", calendar: "", server: "" }
    } else {
      var status = ["unconfigured", "ok", "error"].indexOf(parsed.status) >= 0 ? parsed.status : "error"
      var error = ["auth", "network", "server", "events"].indexOf(parsed.error) >= 0 ? parsed.error : "server"
      root.sync = { status: status, error: status === "error" ? error : "",
                    detail: cleanField(parsed.detail, 160), calendar: cleanField(parsed.calendar, 60),
                    server: cleanField(parsed.server, 80),
                    count: typeof parsed.count === "number" && parsed.count >= 0 && parsed.count <= 10000 ? Math.floor(parsed.count) : -1,
                    pushed: typeof parsed.pushed === "number" && parsed.pushed >= 0 ? Math.floor(parsed.pushed) : 0,
                    deleted: typeof parsed.deleted === "number" && parsed.deleted >= 0 ? Math.floor(parsed.deleted) : 0,
                    at: status === "ok" ? new Date() : null }
    }
    if (root.sync.status === "error" && root.sync.error === "network") retry.restart(); else retry.stop()
    if (root.syncAgain) { root.syncAgain = false; root.requestSync() }
  }

  Process {
    id: syncer
    command: ["timeout", "-k", "5", "180", "python3", root.helperPath, "sync", root.storePath]
    stdout: StdioCollector { id: syncOut }
    onExited: function(exitCode) { root.syncDone(exitCode, String(syncOut.text)) }
  }

  Timer { id: syncSoon; interval: 1500; onTriggered: root.requestSync() }
  Timer { id: retry; interval: 5 * 60 * 1000; onTriggered: root.requestSync() }

  function shellQuote(s) { return "'" + String(s).replace(/'/g, "'\\''") + "'" }

  function connectCalendar() {
    root.close()
    Quickshell.execDetached(["omarchy-launch-floating-terminal-with-presentation",
                             "python3 " + root.shellQuote(root.helperPath) + " setup"])
  }

  function syncText() {
    var s = root.sync
    var where = s.server === "google" ? "Google Calendar"
      : /(^|\.)icloud\.com$/.test(s.server) ? "iCloud" : s.server
    if (syncer.running && s.status !== "unconfigured") return strings.t("sync.running").arg(where || s.calendar)
    switch (s.status) {
    case "unconfigured": return strings.t("sync.unconfigured")
    case "ok":
      var line = strings.tn("sync.ok", s.count).arg(Commons.I18n.formatNumber(s.count)).arg(s.calendar).arg(where)
        .arg(s.at ? root.timeText(s.at.getHours() * 60 + s.at.getMinutes()) : "")
      if (s.pushed > 0 || s.deleted > 0)
        line += " " + strings.t("sync.changed").arg(Commons.I18n.formatNumber(s.pushed)).arg(Commons.I18n.formatNumber(s.deleted))
      return line
    case "error":
      if (s.error === "auth") return strings.t("sync.error.auth").arg(where)
      if (s.error === "network") return strings.t("sync.error.network").arg(where)
      if (s.error === "events") return strings.t("sync.error.events")
      if (s.error === "helper") return strings.t("sync.error.helper")
      return strings.t("sync.error.server").arg(where).arg(s.detail)
    }
    return ""
  }

  // ---- Text
  function dateText(d) {
    var date = new Date(2000, 0, 1)
    date.setFullYear(d.y, d.m - 1, d.d)
    return date.toLocaleDateString(root.formatLocale, Locale.ShortFormat)
  }

  function timeText(minutes) {
    var date = new Date(2000, 0, 1, Math.floor(minutes / 60), minutes % 60)
    return date.toLocaleTimeString(root.formatLocale, Locale.ShortFormat)
  }

  function dueText(item) {
    var day = item.days < 0 ? strings.t("due.past")
      : item.days === 0 ? strings.t("due.today")
      : item.days === 1 ? strings.t("due.tomorrow")
      : strings.tn("due.days", item.days).arg(Commons.I18n.formatNumber(item.days))
    return item.time >= 0 && item.days >= 0 && item.days <= 1 ? strings.t("at").arg(day).arg(root.timeText(item.time)) : day
  }

  function detailText(item) {
    var parts = [root.dateText(item.next)]
    if (item.time >= 0) parts.push(root.timeText(item.time))
    if (item.age > 0) {
      parts.push(item.kind === "birthday"
        ? strings.tn("turns", item.age).arg(Commons.I18n.formatNumber(item.age))
        : strings.tn("years", item.age).arg(Commons.I18n.formatNumber(item.age)))
    } else if (item.repeat !== "none") {
      parts.push(strings.t("repeat." + item.repeat))
    }
    return parts.join(" · ")
  }

  function errorText(error) {
    var file = root.storePath
    switch (error) {
    case "access": case "emptyFile": case "invalid": case "tooLarge": case "wouldBeTooLarge": case "write":
      return strings.t("error." + error).arg(file)
    case "busy": case "title": case "kind": case "date": case "time": case "repeat":
      return strings.t("error." + error)
    case "full":
      return strings.tn("error.full", Model.MAX_ITEMS).arg(Commons.I18n.formatNumber(Model.MAX_ITEMS))
    }
    return ""
  }

  function shortTitle(t) { return t.length > 16 ? t.slice(0, 15) + "…" : t }

  // ---- Bar
  WidgetButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    active: root.soon !== null && root.soon.days === 0
    text: root.soon ? root.kindIcons[root.soon.kind] + " " + root.shortTitle(root.soon.title) : root.icon
    tooltipText: root.upcoming
      ? strings.t("tooltip.next").arg(root.upcoming.title).arg(root.dueText(root.upcoming))
      : strings.t("tooltip.none")
    onPressed: function(mouseButton) { root.toggle() }
  }

  // ---- Panel
  component Label: Text {
    textFormat: Text.PlainText
    color: Commons.Color.popups.text
    font.family: Style.font.family
    font.pixelSize: Style.font.body
  }

  component Caption: Label {
    color: Commons.Color.muted
    font.pixelSize: Style.font.caption
    wrapMode: Text.Wrap
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.panelOpen
    centerOnBar: false
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(440))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: FocusScope {
      id: body
      anchors.fill: parent
      implicitHeight: column.implicitHeight

      property string kind: "birthday"
      property string repeat: "year"
      property var pendingInput: null

      function setKind(k) {
        body.kind = k
        body.repeat = Model.defaultRepeat(k)
      }

      function resetForm(all) {
        titleField.text = ""
        timeField.text = ""
        dateField.text = Model.formatDate(root.today)
        if (all) setKind("birthday")
        else body.repeat = Model.defaultRepeat(body.kind)
        titleField.forceActiveFocus()
      }

      function submit() {
        var input = { title: titleField.text, kind: body.kind, date: dateField.text,
                      time: timeField.text, repeat: body.repeat }
        root.addEvent(input)
        body.pendingInput = input
      }

      function opening() {
        root.newDay()
        store.clearTransientError()
        store.refresh()
        body.resetForm(true)
      }
      Component.onCompleted: if (root.panelOpen) opening()

      Connections {
        target: root
        function onPanelOpenChanged() { if (root.panelOpen) body.opening() }
        function onAddSettled(saved) {
          var p = body.pendingInput
          body.pendingInput = null
          if (saved && p && titleField.text === p.title && dateField.text === p.date) body.resetForm(false)
        }
      }

      Column {
        id: column
        width: parent.width
        spacing: Style.space(10)

        Row {
          width: parent.width
          Label {
            width: parent.width - countLabel.width
            text: strings.t("title")
            font.pixelSize: Style.font.subtitle
            font.bold: true
          }
          Label {
            id: countLabel
            anchors.verticalCenter: parent.verticalCenter
            text: strings.tn("count", store.items.length).arg(Commons.I18n.formatNumber(store.items.length))
            color: Commons.Color.muted
            font.pixelSize: Style.font.bodySmall
          }
        }

        // ---- Calendar connection
        Row {
          width: parent.width
          spacing: Style.space(8)
          visible: root.sync.status !== "unknown"

          Caption {
            id: syncLabel
            anchors.verticalCenter: parent.verticalCenter
            width: parent.width - syncButton.width - parent.spacing
            text: root.syncText()
            color: root.sync.status === "error" ? Commons.Color.warning : Commons.Color.muted
          }
          Button {
            id: syncButton
            anchors.verticalCenter: parent.verticalCenter
            text: root.sync.status === "unconfigured" ? strings.t("sync.connect")
                : root.sync.status === "error" && root.sync.error === "auth" ? strings.t("sync.reconnect")
                : strings.t("sync.now")
            foreground: Commons.Color.popups.text
            bordered: true
            onClicked: {
              if (root.sync.status === "unconfigured" || (root.sync.status === "error" && root.sync.error === "auth"))
                root.connectCalendar()
              else
                root.requestSync()
            }
          }
        }

        // ---- Add form
        TextField {
          id: titleField
          width: parent.width
          focus: true
          maximumLength: Model.MAX_TITLE
          placeholderText: strings.t("field.title")
          foreground: Commons.Color.popups.text
          KeyNavigation.tab: kindGroup
          Keys.onReturnPressed: body.submit()
          Keys.onEnterPressed: body.submit()
          Keys.onEscapePressed: root.close()
        }

        ButtonGroup {
          id: kindGroup
          spacing: Style.space(4)
          value: body.kind
          foreground: Commons.Color.popups.text
          background: Commons.Color.popups.background
          options: [
            { value: "birthday", label: strings.t("kind.birthday") },
            { value: "anniversary", label: strings.t("kind.anniversary") },
            { value: "meeting", label: strings.t("kind.meeting") },
            { value: "reminder", label: strings.t("kind.reminder") }
          ]
          onChanged: function(value) { body.setKind(value) }
          KeyNavigation.tab: dateField
        }

        Row {
          width: parent.width
          spacing: Style.space(6)
          TextField {
            id: dateField
            width: Style.space(104)
            maximumLength: 10
            placeholderText: "YYYY-MM-DD"
            foreground: Commons.Color.popups.text
            KeyNavigation.tab: timeField
            Keys.onReturnPressed: body.submit()
            Keys.onEnterPressed: body.submit()
            Keys.onEscapePressed: root.close()
          }
          TextField {
            id: timeField
            width: Style.space(64)
            maximumLength: 5
            placeholderText: strings.t("field.time")
            foreground: Commons.Color.popups.text
            KeyNavigation.tab: repeatGroup
            Keys.onReturnPressed: body.submit()
            Keys.onEnterPressed: body.submit()
            Keys.onEscapePressed: root.close()
          }
          Item {
            width: parent.width - dateField.width - timeField.width - addButton.width - parent.spacing * 3
            height: addButton.height
          }
          Button {
            id: addButton
            anchors.verticalCenter: parent.verticalCenter
            text: strings.t("add")
            foreground: Commons.Color.popups.text
            bordered: true
            onClicked: body.submit()
          }
        }

        ButtonGroup {
          id: repeatGroup
          spacing: Style.space(4)
          value: body.repeat
          foreground: Commons.Color.popups.text
          background: Commons.Color.popups.background
          options: [
            { value: "none", label: strings.t("repeat.none") },
            { value: "year", label: strings.t("repeat.year") },
            { value: "month", label: strings.t("repeat.month") },
            { value: "week", label: strings.t("repeat.week") }
          ]
          onChanged: function(value) { body.repeat = value }
          KeyNavigation.tab: titleField
        }

        Caption {
          width: parent.width
          text: strings.t("field.hint")
        }

        Label {
          visible: text !== ""
          width: parent.width
          wrapMode: Text.Wrap
          text: root.errorText(store.error)
          color: Commons.Color.urgent
          font.pixelSize: Style.font.bodySmall
        }

        Label {
          visible: store.items.length === 0 && store.error === ""
          width: parent.width
          text: strings.t("empty")
          color: Commons.Color.muted
          horizontalAlignment: Text.AlignHCenter
          topPadding: Style.space(4)
          bottomPadding: Style.space(4)
        }

        // ---- List, soonest first, past one-off events last
        ListView {
          id: list
          visible: root.scheduled.length > 0
          width: parent.width
          height: Math.min(contentHeight, Style.space(320))
          clip: true
          spacing: Style.space(6)
          boundsBehavior: Flickable.StopAtBounds
          model: root.scheduled

          delegate: Item {
            id: row
            required property var modelData
            width: list.width
            height: Math.max(info.implicitHeight, due.implicitHeight) + Style.space(12)
            opacity: modelData.past ? 0.55 : 1
            readonly property bool isSoon: !modelData.past && modelData.days <= 1

            Rectangle {
              anchors.fill: parent
              radius: Style.cornerRadius
              color: Qt.rgba(Commons.Color.popups.text.r, Commons.Color.popups.text.g, Commons.Color.popups.text.b,
                             rowMouse.containsMouse ? 0.10 : 0.05)
            }

            MouseArea {
              id: rowMouse
              anchors.fill: parent
              hoverEnabled: true
              acceptedButtons: Qt.NoButton
            }

            Label {
              id: kindIcon
              anchors { left: parent.left; leftMargin: Style.space(10); verticalCenter: parent.verticalCenter }
              width: Style.space(20)
              text: root.kindIcons[row.modelData.kind]
              color: row.isSoon ? Commons.Color.accent : Commons.Color.muted
              font.pixelSize: Style.font.subtitle
            }

            Column {
              id: info
              anchors {
                left: kindIcon.right; right: due.left
                verticalCenter: parent.verticalCenter
                leftMargin: Style.space(6); rightMargin: Style.space(8)
              }
              spacing: Style.space(2)
              Label {
                width: parent.width
                elide: Text.ElideRight
                text: row.modelData.title
                font.bold: true
              }
              Caption {
                width: parent.width
                text: root.detailText(row.modelData)
              }
            }

            Label {
              id: due
              anchors { right: deleteButton.left; rightMargin: Style.space(8); verticalCenter: parent.verticalCenter }
              text: root.dueText(row.modelData)
              color: row.isSoon ? Commons.Color.warning : Commons.Color.popups.text
              font.pixelSize: Style.font.bodySmall
              font.bold: row.isSoon
            }

            Text {
              id: deleteButton
              anchors { right: parent.right; rightMargin: Style.space(8); verticalCenter: parent.verticalCenter }
              textFormat: Text.PlainText
              text: "\u{F0156}"
              color: deleteMouse.containsMouse ? Commons.Color.accent : Commons.Color.muted
              opacity: rowMouse.containsMouse || deleteMouse.containsMouse ? 1 : 0.5
              font.family: Style.font.family
              font.pixelSize: Style.font.subtitle

              Accessible.role: Accessible.Button
              Accessible.name: strings.t("delete").arg(row.modelData.title)

              MouseArea {
                id: deleteMouse
                anchors.fill: parent
                anchors.margins: -Style.space(4)
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: store.remove(row.modelData.id)
              }
            }
          }
        }
      }
    }
  }
}
