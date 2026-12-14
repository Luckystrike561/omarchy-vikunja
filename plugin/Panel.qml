import QtQuick
import Quickshell
import Quickshell.Io
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Bar icon counting open Vikunja tasks, and a keyboard-driven panel over them.
// Every Vikunja and herdr call goes through the vikunja-tasks CLI, so the shell
// never holds the API token.
Panel {
  id: root
  moduleName: "luckystrike561.vikunja"
  ipcTarget: "luckystrike561.vikunja"
  manageIpc: false

  readonly property string cli: "vikunja-tasks"
  readonly property int maxTasks: 200
  readonly property int maxTitleChars: 200
  readonly property int maxNameChars: 100
  readonly property int maxLabels: 10
  readonly property int maxPreviewChars: 1200
  readonly property int maxUrlChars: 500
  readonly property int maxErrorChars: 300
  readonly property int maxInstructionsChars: 2000
  readonly property int maxVisibleRows: 12
  readonly property int maxPreviewLines: 6
  readonly property int millisecondsPerSecond: 1000

  property var tasks: []
  property bool loaded: false
  property string loadError: ""
  property string filterText: ""
  property int selectedIndex: 0
  // "browse" reads single keys as commands. "filter" and "instructions" type
  // into the line above the list.
  property string inputMode: "browse"
  property string listOutput: ""
  property string listErrors: ""
  property string completeErrors: ""

  readonly property int refreshIntervalSec: Math.max(0, Number(setting("refreshIntervalSec", 600)) || 0)
  readonly property var visibleTasks: matchingTasks(tasks, filterText)
  readonly property var selectedTask: visibleTasks.length > 0 ? visibleTasks[Math.min(selectedIndex, visibleTasks.length - 1)] : null
  readonly property bool editing: inputMode !== "browse"
  readonly property var formatLocale: Qt.locale(Commons.I18n.formatLocale)
  readonly property Item inputLine: panel.loadedContent ? panel.loadedContent.inputLine : null
  readonly property Item keyCatcher: panel.loadedContent

  implicitWidth: button.implicitWidth
  implicitHeight: button.implicitHeight

  onFilterTextChanged: selectedIndex = 0

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  function open() {
    refresh()
    root.controller.show()
  }

  function close() {
    leaveInput()
    root.controller.hide()
  }

  function toggle() {
    if (root.opened) root.close()
    else root.open()
  }

  function dismiss() {
    if (root.filterText !== "") clearFilter()
    else close()
  }

  function refresh() {
    if (listProcess.running) return
    root.listOutput = ""
    root.listErrors = ""
    listProcess.running = true
  }

  function matchingTasks(all, query) {
    var needle = query.trim().toLowerCase()
    if (needle === "") return all
    return all.filter(function(task) {
      var haystack = [task.title, task.project, task.repo].concat(task.labels).join(" ").toLowerCase()
      return haystack.indexOf(needle) !== -1
    })
  }

  function boundedText(value, limit) {
    return String(value === undefined || value === null ? "" : value).slice(0, limit)
  }

  function sanitizedTask(raw) {
    var id = Number(raw && raw.id)
    if (!Number.isInteger(id) || id <= 0) return null
    var due = raw.due ? new Date(raw.due) : null
    return {
      id: id,
      title: boundedText(raw.title, maxTitleChars),
      project: boundedText(raw.project, maxNameChars),
      repo: boundedText(raw.repo, maxNameChars),
      due: due && !isNaN(due.getTime()) ? due : null,
      labels: Array.isArray(raw.labels)
        ? raw.labels.slice(0, maxLabels).map(function(label) { return boundedText(label, maxNameChars) })
        : [],
      preview: boundedText(raw.preview, maxPreviewChars).trim(),
      url: boundedText(raw.url, maxUrlChars)
    }
  }

  function lastLine(output) {
    var lines = String(output || "").trim().split("\n")
    return lines[lines.length - 1].slice(0, maxErrorChars)
  }

  function applyList(exitCode) {
    root.loaded = true
    if (exitCode !== 0) {
      root.loadError = lastLine(root.listErrors) || ("vikunja-tasks list exited with " + exitCode)
      return
    }
    var parsed
    try {
      parsed = JSON.parse(root.listOutput)
    } catch (error) {
      parsed = null
    }
    if (!Array.isArray(parsed)) {
      root.loadError = "vikunja-tasks list printed no task array"
      return
    }
    root.loadError = ""
    root.tasks = parsed.slice(0, maxTasks).map(sanitizedTask).filter(function(task) { return task !== null })
    moveSelection(0)
  }

  function moveSelection(delta) {
    root.selectedIndex = Math.max(0, Math.min(visibleTasks.length - 1, selectedIndex + delta))
  }

  function dispatchSelected(instructions) {
    var task = selectedTask
    if (!task) return
    Quickshell.execDetached([cli, "dispatch", String(task.id), boundedText(instructions, maxInstructionsChars)])
    close()
  }

  function completeSelected() {
    var task = selectedTask
    if (!task || completeProcess.running) return
    root.completeErrors = ""
    completeProcess.command = [cli, "done", String(task.id)]
    completeProcess.running = true
  }

  function openSelected() {
    var task = selectedTask
    if (!task || !/^https?:\/\//.test(task.url)) return
    Qt.openUrlExternally(task.url)
    close()
  }

  function beginInput(mode) {
    if (mode === "instructions" && !selectedTask) return
    root.inputMode = mode
    if (!inputLine) return
    inputLine.text = mode === "filter" ? root.filterText : ""
    Qt.callLater(function() { if (root.inputLine) root.inputLine.forceActiveFocus() })
  }

  function leaveInput() {
    root.inputMode = "browse"
    if (inputLine) inputLine.text = root.filterText
    if (keyCatcher) keyCatcher.forceActiveFocus()
  }

  function clearFilter() {
    root.filterText = ""
    if (inputLine) inputLine.text = ""
  }

  function submitInput(text) {
    if (root.inputMode === "instructions") dispatchSelected(text)
    else leaveInput()
  }

  function cancelInput() {
    if (root.inputMode === "filter") clearFilter()
    leaveInput()
  }

  function dueLabel(task) {
    return task.due ? task.due.toLocaleDateString(root.formatLocale, "d MMM") : ""
  }

  function isOverdue(task) {
    return task.due !== null && task.due < new Date()
  }

  readonly property string statusText: listProcess.running && !loaded
    ? strings.t("status.loading")
    : strings.tn("status.count", visibleTasks.length).arg(Commons.I18n.formatNumber(visibleTasks.length))

  readonly property string emptyText: !loaded
    ? strings.t("status.loading")
    : (filterText !== "" ? strings.t("empty.filtered") : strings.t("empty.none"))

  readonly property string hintText: inputMode === "instructions"
    ? strings.t("hints.instructions")
    : (inputMode === "filter" ? strings.t("hints.filter") : strings.t("hints.browse"))

  ShellIpc {
    target: root.ipcTarget
    function open(): void { root.open() }
    function close(): void { root.close() }
    function show(): void { root.open() }
    function hide(): void { root.close() }
    function toggle(): void { root.toggle() }
    function refresh(): void { root.refresh() }
  }

  Timer {
    interval: Math.max(1, root.refreshIntervalSec) * root.millisecondsPerSecond
    running: root.refreshIntervalSec > 0
    repeat: true
    triggeredOnStart: true
    onTriggered: root.refresh()
  }

  Process {
    id: listProcess
    command: [root.cli, "list"]
    stdout: StdioCollector {
      id: listStdout
      waitForEnd: true
      onStreamFinished: root.listOutput = text
    }
    stderr: StdioCollector {
      id: listStderr
      waitForEnd: true
      onStreamFinished: root.listErrors = text
    }
    onExited: function(exitCode) {
      root.listOutput = String(listStdout.text || root.listOutput)
      root.listErrors = String(listStderr.text || root.listErrors)
      root.applyList(exitCode)
    }
  }

  Process {
    id: completeProcess
    stderr: StdioCollector {
      id: completeStderr
      waitForEnd: true
      onStreamFinished: root.completeErrors = text
    }
    onExited: function(exitCode) {
      if (exitCode === 0) {
        root.refresh()
        return
      }
      root.loadError = root.lastLine(completeStderr.text || root.completeErrors) || ("vikunja-tasks done exited with " + exitCode)
    }
  }

  BarIconButton {
    id: button
    anchors.fill: parent
    bar: root.bar
    text: "\u{F0756}"
    labelText: root.tasks.length > 0 ? Commons.I18n.formatNumber(root.tasks.length) : ""
    tooltipText: strings.t("tooltip")
    onPressed: function(mouseButton) {
      if (mouseButton === Qt.MiddleButton) root.refresh()
      else root.toggle()
    }
  }

  KeyboardPanel {
    id: panel
    anchorItem: button
    owner: root
    bar: root.bar
    open: root.opened
    focusTarget: panel.loadedContent
    contentWidth: panel.fittedContentWidth(Style.space(560))
    contentHeight: panel.fittedContentHeight(panel.loadedContentHeight)

    content: PanelKeyCatcher {
      id: keyCatcher
      property alias inputLine: inputLine
      anchors.fill: parent
      implicitHeight: column.implicitHeight
      blocked: root.editing
      onMoveRequested: function(dx, dy) { if (dy !== 0) root.moveSelection(dy) }
      onActivateRequested: root.dispatchSelected("")
      onCloseRequested: root.dismiss()
      onTabRequested: function(direction) { root.switchPanel(direction) }
      onTextKey: function(key) {
        if (key === "/") root.beginInput("filter")
        else if (key === "i") root.beginInput("instructions")
        else if (key === "d") root.completeSelected()
        else if (key === "o") root.openSelected()
        else if (key === "r") root.refresh()
      }

      Column {
        id: column
        width: parent.width
        spacing: Style.spacing.lg

        Item {
          width: parent.width
          implicitHeight: titleText.implicitHeight

          PlainText {
            id: titleText
            anchors.left: parent.left
            text: strings.t("title")
            font.pixelSize: Style.font.subtitle
            font.bold: true
          }

          PlainText {
            anchors.right: parent.right
            anchors.baseline: titleText.baseline
            color: Commons.Color.muted
            text: root.statusText
          }
        }

        Rectangle {
          visible: root.editing || root.filterText !== ""
          width: parent.width
          height: visible ? Style.spacing.controlHeight : 0
          radius: Style.cornerRadius
          color: Style.hoverFill

          PlainText {
            id: inputPrompt
            anchors.left: parent.left
            anchors.leftMargin: Style.spacing.controlPaddingX
            anchors.verticalCenter: parent.verticalCenter
            color: Commons.Color.muted
            text: root.inputMode === "instructions"
              ? strings.t("input.instructions").arg(root.selectedTask ? root.selectedTask.id : "")
              : "/"
          }

          TextInput {
            id: inputLine
            anchors.left: inputPrompt.right
            anchors.leftMargin: Style.spacing.sm
            anchors.right: parent.right
            anchors.rightMargin: Style.spacing.controlPaddingX
            anchors.verticalCenter: parent.verticalCenter
            clip: true
            readOnly: !root.editing
            maximumLength: root.maxInstructionsChars
            color: Commons.Color.popups.text
            selectionColor: Commons.Color.accent
            font.family: Style.font.family
            font.pixelSize: Style.font.body
            onTextChanged: if (root.inputMode === "filter") root.filterText = text
            Keys.onPressed: function(event) {
              if (event.key === Qt.Key_Escape) root.cancelInput()
              else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) root.submitInput(text)
              else if (event.key === Qt.Key_Down) root.moveSelection(1)
              else if (event.key === Qt.Key_Up) root.moveSelection(-1)
              else return
              event.accepted = true
            }
          }
        }

        ListView {
          id: taskList
          width: parent.width
          height: Math.min(count, root.maxVisibleRows) * Style.spacing.popupRowHeight
          visible: count > 0
          clip: true
          interactive: count > root.maxVisibleRows
          boundsBehavior: Flickable.StopAtBounds
          model: root.visibleTasks
          currentIndex: root.selectedIndex
          highlightFollowsCurrentItem: false
          onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)

          delegate: Rectangle {
            id: row
            required property var modelData
            required property int index
            width: taskList.width
            height: Style.spacing.popupRowHeight
            radius: Style.cornerRadius
            color: row.index === root.selectedIndex ? Style.hoverFill : "transparent"

            PlainText {
              id: idText
              anchors.left: parent.left
              anchors.leftMargin: Style.spacing.controlPaddingX
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(44)
              color: Commons.Color.muted
              text: "#" + row.modelData.id
            }

            PlainText {
              id: dueText
              anchors.right: parent.right
              anchors.rightMargin: Style.spacing.controlPaddingX
              anchors.verticalCenter: parent.verticalCenter
              color: root.isOverdue(row.modelData) ? Commons.Color.urgent : Commons.Color.muted
              text: root.dueLabel(row.modelData)
            }

            PlainText {
              id: targetText
              anchors.right: dueText.left
              anchors.rightMargin: dueText.text !== "" ? Style.spacing.lg : 0
              anchors.verticalCenter: parent.verticalCenter
              width: Math.min(implicitWidth, Style.space(120))
              color: row.modelData.repo !== "" ? Commons.Color.accent : Commons.Color.muted
              text: row.modelData.repo !== "" ? row.modelData.repo : row.modelData.project
            }

            PlainText {
              anchors.left: idText.right
              anchors.right: targetText.left
              anchors.rightMargin: Style.spacing.lg
              anchors.verticalCenter: parent.verticalCenter
              text: row.modelData.title
            }

            MouseArea {
              anchors.fill: parent
              cursorShape: Qt.PointingHandCursor
              onClicked: root.selectedIndex = row.index
              onDoubleClicked: {
                root.selectedIndex = row.index
                root.dispatchSelected("")
              }
            }
          }
        }

        PlainText {
          visible: taskList.count === 0 && root.loadError === ""
          width: parent.width
          color: Commons.Color.muted
          text: root.emptyText
        }

        PlainText {
          visible: root.loadError !== ""
          width: parent.width
          wrapMode: Text.Wrap
          color: Commons.Color.urgent
          text: root.loadError
        }

        PlainText {
          visible: text !== ""
          width: parent.width
          wrapMode: Text.Wrap
          maximumLineCount: root.maxPreviewLines
          color: Commons.Color.muted
          text: root.selectedTask ? root.selectedTask.preview : ""
        }

        PlainText {
          width: parent.width
          wrapMode: Text.Wrap
          color: Commons.Color.muted
          font.pixelSize: Style.font.caption
          text: root.hintText
        }
      }
    }
  }
}
