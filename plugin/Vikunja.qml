import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Commons
import qs.Ui

// Floating, keyboard-driven list of open Vikunja tasks, summoned by
// `omarchy-shell shell toggle luckystrike561.vikunja`. Every Vikunja and herdr
// call goes through the vikunja-tasks CLI, so the shell never holds the token.
Item {
  id: root

  property var shell: null
  property var manifest: null

  readonly property string pluginId: (manifest && manifest.id) || "luckystrike561.vikunja"
  readonly property string cli: "vikunja-tasks"
  readonly property int maxTasks: 200
  readonly property int maxTitleChars: 200
  readonly property int maxNameChars: 100
  readonly property int maxLabels: 10
  readonly property int maxUrlChars: 500
  readonly property int maxErrorChars: 300
  readonly property int maxInstructionsChars: 2000
  readonly property int maxAddChars: 4000
  readonly property int maxWorkspaceLabelChars: 60
  // Longest omp may take before vikunja-tasks add gives up.
  readonly property int addTimeoutMs: 130000
  readonly property int maxDescriptionChars: 20000
  readonly property int maxComments: 50
  // Vikunja's scale: 1 low, 2 medium, 3 high, 4 urgent, 5 do now.
  readonly property int maxPriority: 5
  readonly property int urgentPriority: 4
  readonly property int maxCommentChars: 4000
  // Share of the focused monitor the card may cover. The list takes whatever
  // height the header and hints leave inside that share.
  readonly property real widthFraction: 0.5
  readonly property real heightFraction: 0.7
  readonly property int minCardWidth: Style.space(560)

  property bool opened: false
  property var tasks: []
  property bool loaded: false
  property string loadError: ""
  property string filterText: ""
  property int selectedIndex: 0
  // Project title of the active tab, "" for every project.
  property string activeProject: ""
  property bool adding: false
  property int selectAfterRefresh: 0
  // The herdr workspace picker a or i opens before a task runs.
  property bool picking: false
  property var pickOptions: []
  property int pickIndex: 0
  property int pickTaskId: 0
  property string pickInstructions: ""
  property string pickError: ""
  property string workspacesOutput: ""
  property string workspacesErrors: ""
  // "browse" reads single keys as commands. "filter" and "instructions" type
  // into the line above the list.
  property string inputMode: "browse"
  property string listOutput: ""
  property string listErrors: ""
  property string completeErrors: ""
  // "list" or "detail", the task Enter opened.
  property string view: "list"
  property int detailId: 0
  property int detailRunningId: 0
  property var detail: null
  property string detailError: ""
  property string detailOutput: ""
  property string detailErrors: ""

  readonly property var projectTabs: tabsOf(tasks)
  readonly property int activeTabIndex: Math.max(0, projectTabs.findIndex(function(tab) { return tab.project === activeProject }))
  readonly property var visibleTasks: matchingTasks(tasksIn(tasks, activeProject), filterText)
  readonly property var selectedTask: visibleTasks.length > 0 ? visibleTasks[Math.min(selectedIndex, visibleTasks.length - 1)] : null
  // The task the action keys act on: the one open in the detail view, else the
  // selected row.
  readonly property var currentTask: view === "detail" && detail !== null ? detail : selectedTask
  readonly property bool editing: inputMode !== "browse"
  readonly property var formatLocale: Qt.locale(Commons.I18n.formatLocale)
  readonly property int rowHeight: Style.spacing.popupRowHeight
  readonly property int visibleRows: Math.max(1, Math.floor(taskList.height / rowHeight))

  onFilterTextChanged: selectedIndex = 0
  onActiveProjectChanged: {
    selectedIndex = 0
    if (stateFile.ready) stateFile.setText(JSON.stringify({ activeProject: activeProject }) + "\n")
  }

  // The shell unloads the overlay when it hides, so the active tab lives on disk.
  FileView {
    id: stateFile
    property bool ready: false
    path: (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/omarchy/" + root.pluginId + ".json"
    blockLoading: true
    printErrors: false
    onLoaded: {
      var saved
      try {
        saved = JSON.parse(text())
      } catch (error) {
        saved = null
      }
      root.activeProject = saved && typeof saved.activeProject === "string" ? root.boundedText(saved.activeProject, root.maxNameChars) : ""
      ready = true
    }
    onLoadFailed: ready = true
  }

  // vikunja-tasks add runs detached and rewrites this file once the task
  // exists. The first read is an earlier add, so only a change counts. A file
  // that did not exist yet cannot be watched, hence the poll while adding.
  FileView {
    id: lastAddedFile
    property bool primed: false
    property string seen: ""
    path: (Quickshell.env("XDG_STATE_HOME") || Quickshell.env("HOME") + "/.local/state") + "/vikunja-tasks/last-added.json"
    blockLoading: true
    printErrors: false
    watchChanges: true
    onFileChanged: reload()
    onLoaded: {
      var current = text()
      if (primed && current !== seen) root.taskAdded(current)
      seen = current
      primed = true
    }
    onLoadFailed: primed = true
  }

  Timer {
    interval: 1000
    repeat: true
    running: root.adding
    onTriggered: lastAddedFile.reload()
  }

  Timer {
    id: addTimeout
    interval: root.addTimeoutMs
    onTriggered: root.adding = false
  }

  Commons.Translations {
    id: strings
    directory: Qt.resolvedUrl("i18n")
  }

  // Called by the shell on every summon.
  function open(payloadJson) {
    root.opened = true
    root.view = "list"
    leaveInput()
    refresh()
  }

  // Called by the shell when it hides the plugin.
  function close() {
    root.opened = false
    root.inputMode = "browse"
  }

  function dismiss() {
    root.close()
    if (root.shell && typeof root.shell.hide === "function") root.shell.hide(root.pluginId)
  }

  function stepBack() {
    if (root.view === "detail") closeDetail()
    else if (root.filterText !== "") clearFilter()
    else dismiss()
  }

  function openDetail() {
    var task = selectedTask
    if (!task) return
    root.view = "detail"
    root.detail = null
    root.detailError = ""
    root.detailId = task.id
    detailFlick.contentY = 0
    startDetail()
  }

  function closeDetail() {
    root.view = "list"
    root.detailError = ""
  }

  // One show runs at a time. A task opened while another loads is fetched once
  // that run exits.
  function startDetail() {
    if (detailProcess.running) return
    root.detailRunningId = root.detailId
    root.detailOutput = ""
    root.detailErrors = ""
    detailProcess.command = [cli, "show", String(root.detailId)]
    detailProcess.running = true
  }

  function applyDetail(exitCode) {
    if (root.detailRunningId !== root.detailId) {
      startDetail()
      return
    }
    if (exitCode !== 0) {
      root.detailError = lastLine(root.detailErrors) || ("vikunja-tasks show exited with " + exitCode)
      return
    }
    var parsed
    try {
      parsed = JSON.parse(root.detailOutput)
    } catch (error) {
      parsed = null
    }
    var task = sanitizedDetail(parsed)
    if (!task) {
      root.detailError = "vikunja-tasks show printed no task"
      return
    }
    root.detail = task
  }

  function scrollDetail(delta) {
    var bottom = Math.max(0, detailFlick.contentHeight - detailFlick.height)
    detailFlick.contentY = Math.max(0, Math.min(bottom, detailFlick.contentY + delta))
  }

  function openLink(link) {
    if (/^(https?|mailto):/i.test(link)) Qt.openUrlExternally(link)
  }

  function listKey(event, key) {
    if (event.key === Qt.Key_Escape) root.stepBack()
    else if (event.key === Qt.Key_Down || key === "j") root.moveSelection(1)
    else if (event.key === Qt.Key_Up || key === "k") root.moveSelection(-1)
    else if (event.key === Qt.Key_PageDown) root.moveSelection(root.visibleRows)
    else if (event.key === Qt.Key_PageUp) root.moveSelection(-root.visibleRows)
    else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) root.openDetail()
    else if (event.key === Qt.Key_Tab) root.cycleTab(1)
    else if (event.key === Qt.Key_Backtab) root.cycleTab(-1)
    else if (key >= "1" && key <= "9") root.selectTab(Number(key) - 1)
    else if (key === "a") root.openPicker("")
    else if (key === "n") root.beginInput("add")
    else if (key === "/") root.beginInput("filter")
    else if (key === "i") root.beginInput("instructions")
    else if (key === "d") root.completeSelected()
    else if (key === "o") root.openSelected()
    else if (key === "r") root.refresh()
    else return false
    return true
  }

  function detailKey(event, key) {
    var line = Math.round(bodyMetrics.lineSpacing * 3)
    if (event.key === Qt.Key_Escape || event.key === Qt.Key_Backspace || event.key === Qt.Key_Left || key === "h") root.closeDetail()
    else if (event.key === Qt.Key_Down || key === "j") root.scrollDetail(line)
    else if (event.key === Qt.Key_Up || key === "k") root.scrollDetail(-line)
    else if (event.key === Qt.Key_PageDown || event.key === Qt.Key_Space) root.scrollDetail(detailFlick.height - line)
    else if (event.key === Qt.Key_PageUp) root.scrollDetail(line - detailFlick.height)
    else if (key === "a") root.openPicker("")
    else if (key === "i") root.beginInput("instructions")
    else if (key === "d") root.completeSelected()
    else if (key === "o") root.openSelected()
    else return false
    return true
  }

  function pickKey(event, key) {
    if (event.key === Qt.Key_Escape) root.picking = false
    else if (event.key === Qt.Key_Down || key === "j") root.movePick(1)
    else if (event.key === Qt.Key_Up || key === "k") root.movePick(-1)
    else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) root.runPicked()
    // A digit only moves the cursor: one stray key must never start an agent.
    else if (key >= "1" && key <= "9") root.pickIndex = Math.min(Number(key) - 1, root.pickOptions.length - 1)
    else return false
    return true
  }

  function refresh() {
    if (listProcess.running) return
    root.listOutput = ""
    root.listErrors = ""
    listProcess.running = true
  }

  // An "all projects" tab, then one per project with open tasks, by title.
  function tabsOf(all) {
    var counts = ({})
    all.forEach(function(task) { counts[task.project] = (counts[task.project] || 0) + 1 })
    var projects = Object.keys(counts).sort(function(a, b) { return a.localeCompare(b) })
    return [{ project: "", count: all.length }].concat(projects.map(function(project) {
      return { project: project, count: counts[project] }
    }))
  }

  function tasksIn(all, project) {
    return project === "" ? all : all.filter(function(task) { return task.project === project })
  }

  function selectTab(index) {
    if (index < 0 || index >= projectTabs.length) return
    root.activeProject = projectTabs[index].project
  }

  function cycleTab(delta) {
    selectTab((activeTabIndex + delta + projectTabs.length) % projectTabs.length)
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
      priority: Math.max(0, Math.min(maxPriority, Math.floor(Number(raw.priority) || 0))),
      labels: Array.isArray(raw.labels)
        ? raw.labels.slice(0, maxLabels).map(function(label) { return boundedText(label, maxNameChars) })
        : [],
      url: boundedText(raw.url, maxUrlChars)
    }
  }

  function validDate(value) {
    var date = value ? new Date(value) : null
    return date && !isNaN(date.getTime()) ? date : null
  }

  function sanitizedDetail(raw) {
    var task = sanitizedTask(raw)
    if (!task) return null
    task.description = boundedText(raw.description, maxDescriptionChars)
    task.createdBy = boundedText(raw.created_by, maxNameChars)
    task.created = validDate(raw.created)
    task.comments = Array.isArray(raw.comments)
      ? raw.comments.slice(-maxComments).map(function(comment) {
          return {
            author: boundedText(comment && comment.author, maxNameChars),
            created: validDate(comment && comment.created),
            text: boundedText(comment && comment.comment, maxCommentChars)
          }
        })
      : []
    return task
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
    if (!root.tasks.some(function(task) { return task.project === root.activeProject })) root.activeProject = ""
    selectPendingTask()
    moveSelection(0)
  }

  function addTask(text) {
    var request = boundedText(text, maxAddChars).trim()
    leaveInput()
    if (request === "") return
    Quickshell.execDetached([cli, "add", request, activeProject])
    root.adding = true
    addTimeout.restart()
  }

  function taskAdded(raw) {
    var saved
    try {
      saved = JSON.parse(raw)
    } catch (error) {
      saved = null
    }
    var id = Number(saved && saved.id)
    root.adding = false
    addTimeout.stop()
    if (!Number.isInteger(id) || id <= 0) return
    root.selectAfterRefresh = id
    refresh()
  }

  // Shows the task an add created: its tab if the active one hides it, then
  // its row.
  function selectPendingTask() {
    var id = root.selectAfterRefresh
    if (id === 0) return
    root.selectAfterRefresh = 0
    var task = root.tasks.find(function(candidate) { return candidate.id === id })
    if (!task) return
    if (root.activeProject !== "" && root.activeProject !== task.project) root.activeProject = task.project
    root.filterText = ""
    inputLine.text = ""
    root.selectedIndex = Math.max(0, root.visibleTasks.findIndex(function(candidate) { return candidate.id === id }))
  }

  function moveSelection(delta) {
    root.selectedIndex = Math.max(0, Math.min(visibleTasks.length - 1, selectedIndex + delta))
  }

  // The workspace the CLI would pick on its own: the one labeled after the
  // task's repo, else its project.
  function autoWorkspaceLabel(task) {
    return task.repo !== "" ? task.repo : (task.project !== "" ? task.project : "vikunja")
  }

  function openPicker(instructions) {
    var task = currentTask
    if (!task) return
    root.pickTaskId = task.id
    root.pickInstructions = boundedText(instructions, maxInstructionsChars)
    root.pickOptions = []
    root.pickIndex = 0
    root.pickError = ""
    root.picking = true
    if (workspacesProcess.running) return
    root.workspacesOutput = ""
    root.workspacesErrors = ""
    workspacesProcess.running = true
  }

  function applyWorkspaces(exitCode) {
    if (exitCode !== 0) {
      root.pickError = lastLine(root.workspacesErrors) || ("vikunja-tasks workspaces exited with " + exitCode)
      return
    }
    var parsed
    try {
      parsed = JSON.parse(root.workspacesOutput)
    } catch (error) {
      parsed = null
    }
    if (!Array.isArray(parsed)) {
      root.pickError = "vikunja-tasks workspaces printed no list"
      return
    }
    var existing = parsed.filter(function(entry) { return entry && /^[A-Za-z0-9:_-]+$/.test(String(entry.id)) })
      .slice(0, maxTasks)
      .map(function(entry) {
        return { kind: "existing", id: String(entry.id), label: boundedText(entry.label, maxNameChars), cwd: boundedText(entry.cwd, maxUrlChars) }
      })
    var wanted = pickTask() ? autoWorkspaceLabel(pickTask()) : ""
    var match = existing.findIndex(function(entry) { return entry.label === wanted })
    var auto = match >= 0 || wanted === "" ? [] : [{ kind: "auto", id: "", label: wanted, cwd: "" }]
    var named = [{ kind: "named", id: "", label: strings.t("pick.named"), cwd: "" }]
    root.pickOptions = auto.concat(existing, named)
    root.pickIndex = match >= 0 ? match + auto.length : 0
  }

  function pickTask() {
    return root.tasks.find(function(candidate) { return candidate.id === root.pickTaskId }) || currentTask
  }

  function movePick(delta) {
    root.pickIndex = Math.max(0, Math.min(root.pickOptions.length - 1, root.pickIndex + delta))
  }

  // "auto" lets the CLI find or create the workspace named after the repo or
  // project, "named" asks for the label of a fresh one first.
  function runPicked() {
    var option = root.pickOptions[root.pickIndex]
    if (!option) return
    if (option.kind === "named") {
      beginInput("workspace")
      var task = pickTask()
      inputLine.text = task ? boundedText(autoWorkspaceLabel(task), maxWorkspaceLabelChars) : ""
      inputLine.selectAll()
      return
    }
    dispatchTo(option.kind === "existing" ? ["--workspace", option.id] : [])
  }

  function dispatchTo(workspaceArgs) {
    Quickshell.execDetached([cli, "dispatch", String(root.pickTaskId), root.pickInstructions].concat(workspaceArgs))
    root.picking = false
    dismiss()
  }

  function dispatchToNewWorkspace(label) {
    var clean = boundedText(label, maxWorkspaceLabelChars).replace(/[\u0000-\u001f\u007f]/g, " ").trim()
    if (clean === "") return
    leaveInput()
    dispatchTo(["--new-workspace", clean])
  }

  function completeSelected() {
    var task = currentTask
    if (!task || completeProcess.running) return
    root.completeErrors = ""
    completeProcess.command = [cli, "done", String(task.id)]
    completeProcess.running = true
  }

  function openSelected() {
    var task = currentTask
    if (!task || !/^https?:\/\//.test(task.url)) return
    Qt.openUrlExternally(task.url)
    dismiss()
  }

  function beginInput(mode) {
    if (mode === "instructions" && !currentTask) return
    root.inputMode = mode
    inputLine.text = mode === "filter" ? root.filterText : ""
    Qt.callLater(function() { inputLine.forceActiveFocus() })
  }

  function leaveInput() {
    root.inputMode = "browse"
    inputLine.text = root.filterText
    Qt.callLater(function() { keyCatcher.forceActiveFocus() })
  }

  function clearFilter() {
    root.filterText = ""
    inputLine.text = ""
  }

  function submitInput(text) {
    if (root.inputMode === "instructions") {
      leaveInput()
      openPicker(text)
    }
    else if (root.inputMode === "workspace") dispatchToNewWorkspace(text)
    else if (root.inputMode === "add") addTask(text)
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

  // Vikunja's own names: its numbers grow with urgency, the opposite of the
  // usual P1-is-highest convention, so a bare number reads backwards.
  function priorityLabel(priority) {
    return priority > 0 ? strings.t("priority." + priority) : ""
  }

  function dateTimeLabel(date) {
    return date ? date.toLocaleString(root.formatLocale, "d MMM yyyy HH:mm") : ""
  }

  readonly property string detailMeta: {
    var task = currentTask
    if (!task) return ""
    var parts = ["#" + task.id, task.project]
    if (task.repo !== "") parts.push(task.repo)
    if (task.due) parts.push(strings.t("detail.due").arg(dueLabel(task)))
    if (task.priority > 0) parts.push(priorityLabel(task.priority))
    if (task.labels.length > 0) parts.push(task.labels.join(", "))
    if (task.createdBy) parts.push(strings.t("detail.createdBy").arg(task.createdBy).arg(dateTimeLabel(task.created)))
    return parts.filter(function(part) { return part !== "" }).join("  ·  ")
  }

  readonly property string statusText: adding
    ? strings.t("status.adding")
    : (listProcess.running && !loaded
      ? strings.t("status.loading")
      : strings.tn("status.count", visibleTasks.length).arg(Commons.I18n.formatNumber(visibleTasks.length)))

  readonly property string emptyText: !loaded
    ? strings.t("status.loading")
    : (filterText !== "" ? strings.t("empty.filtered") : strings.t("empty.none"))

  readonly property string hintText: inputMode === "workspace"
    ? strings.t("hints.workspace")
    : picking
    ? strings.t("hints.pick")
    : inputMode === "instructions"
    ? strings.t("hints.instructions")
    : inputMode === "add" ? strings.t("hints.add")
    : (inputMode === "filter" ? strings.t("hints.filter")
      : (view === "detail" ? strings.t("hints.detail") : strings.t("hints.browse")))

  Process {
    id: workspacesProcess
    command: [root.cli, "workspaces"]
    stdout: StdioCollector {
      id: workspacesStdout
      waitForEnd: true
      onStreamFinished: root.workspacesOutput = text
    }
    stderr: StdioCollector {
      id: workspacesStderr
      waitForEnd: true
      onStreamFinished: root.workspacesErrors = text
    }
    onExited: function(exitCode) {
      root.workspacesOutput = String(workspacesStdout.text || root.workspacesOutput)
      root.workspacesErrors = String(workspacesStderr.text || root.workspacesErrors)
      root.applyWorkspaces(exitCode)
    }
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
    id: detailProcess
    stdout: StdioCollector {
      id: detailStdout
      waitForEnd: true
      onStreamFinished: root.detailOutput = text
    }
    stderr: StdioCollector {
      id: detailStderr
      waitForEnd: true
      onStreamFinished: root.detailErrors = text
    }
    onExited: function(exitCode) {
      root.detailOutput = String(detailStdout.text || root.detailOutput)
      root.detailErrors = String(detailStderr.text || root.detailErrors)
      root.applyDetail(exitCode)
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
        root.closeDetail()
        root.refresh()
        return
      }
      root.loadError = root.lastLine(completeStderr.text || root.completeErrors) || ("vikunja-tasks done exited with " + exitCode)
    }
  }

  OverlayWindow {
    id: window
    shown: root.opened
    WlrLayershell.namespace: "omarchy-vikunja"

    Rectangle {
      anchors.fill: parent
      color: Commons.Color.menu.scrim
    }

    MouseArea {
      anchors.fill: parent
      onClicked: root.dismiss()
    }

    BorderSurface {
      id: card
      readonly property real maxHeight: Math.min(window.height * root.heightFraction, window.height - Style.gapsOut * 2)
      // Every row of the column but the list, which fills what is left.
      readonly property real chromeHeight: [titleRow, tabRow, inputRow, emptyLine, errorLine, hintLine]
        .filter(function(item) { return item.visible })
        .reduce(function(sum, item) { return sum + item.height + column.spacing }, 0)
      readonly property real listBudget: maxHeight - contentTopInset - contentBottomInset - chromeHeight

      width: Math.min(window.width - Style.gapsOut * 2, Math.max(root.minCardWidth, window.width * root.widthFraction))
      height: Math.min(column.implicitHeight + card.contentTopInset + card.contentBottomInset, maxHeight)
      // Pinned by its top edge where the tallest card would sit, so a shorter
      // list or filter grows and shrinks the card downward without moving it.
      anchors.horizontalCenter: parent.horizontalCenter
      y: Math.round((window.height - maxHeight) / 2)
      radius: Style.cornerRadius
      color: Commons.Color.menu.background
      borderSpec: Border.surfaceSpec("menu", "border", Commons.Color.menu.border, Math.max(1, Style.space(2)))
      padding: Style.spacing.panelPadding

      MouseArea { anchors.fill: parent; onClicked: {} }

      Item {
        id: keyCatcher
        anchors.fill: parent
        focus: true

        Keys.onPressed: function(event) {
          if (root.editing) return
          event.accepted = root.picking ? root.pickKey(event, event.text)
            : root.view === "detail" ? root.detailKey(event, event.text)
            : root.listKey(event, event.text)
        }
      }

      Column {
        id: column
        anchors.left: parent.left
        anchors.right: parent.right
        anchors.top: parent.top
        anchors.topMargin: card.contentTopInset
        anchors.leftMargin: card.contentLeftInset
        anchors.rightMargin: card.contentRightInset
        spacing: Style.spacing.lg

        Item {
          id: titleRow
          width: parent.width
          implicitHeight: titleText.implicitHeight

          PlainText {
            id: titleText
            anchors.left: parent.left
            text: strings.t("title")
            font.pixelSize: Style.font.title
            font.bold: true
          }

          PlainText {
            anchors.right: parent.right
            anchors.baseline: titleText.baseline
            color: Commons.Color.muted
            text: root.statusText
          }
        }

        Flow {
          id: tabRow
          visible: root.view === "list" && !root.picking && root.projectTabs.length > 2
          width: parent.width
          spacing: Style.spacing.sm

          Repeater {
            model: root.projectTabs

            Rectangle {
              id: tab
              required property var modelData
              required property int index
              readonly property bool active: tab.index === root.activeTabIndex
              width: tabText.implicitWidth + Style.spacing.controlPaddingX * 2
              height: Style.spacing.controlHeight
              radius: Style.cornerRadius
              color: tab.active ? Commons.Color.menu.selectedBackground : Style.hoverFill

              PlainText {
                id: tabText
                anchors.centerIn: parent
                color: tab.active ? Commons.Color.accent : Commons.Color.menu.text
                font.bold: tab.active
                text: strings.t("tabs.label")
                  .arg(tab.index < 9 ? String(tab.index + 1) : "")
                  .arg(tab.modelData.project === "" ? strings.t("tabs.all") : tab.modelData.project)
                  .arg(Commons.I18n.formatNumber(tab.modelData.count))
                  .trim()
              }

              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: root.selectTab(tab.index)
              }
            }
          }
        }

        Rectangle {
          id: inputRow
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
              ? strings.t("input.instructions").arg(root.currentTask ? root.currentTask.id : "")
              : root.inputMode === "add"
                ? (root.activeProject !== "" ? strings.t("input.addIn").arg(root.activeProject) : strings.t("input.add"))
                : root.inputMode === "workspace" ? strings.t("input.workspace")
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
            maximumLength: root.inputMode === "add" ? root.maxAddChars
              : root.inputMode === "workspace" ? root.maxWorkspaceLabelChars
              : root.maxInstructionsChars
            color: Commons.Color.menu.text
            selectionColor: Commons.Color.accent
            font.family: Style.font.menuFamily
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
          height: Math.min(count * root.rowHeight,
                           Math.max(1, Math.floor(card.listBudget / root.rowHeight)) * root.rowHeight)
          visible: count > 0 && root.view === "list" && !root.picking
          clip: true
          interactive: count * root.rowHeight > height
          boundsBehavior: Flickable.StopAtBounds
          model: root.visibleTasks
          currentIndex: root.selectedIndex
          highlightFollowsCurrentItem: false
          onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)

          delegate: Rectangle {
            id: row
            required property var modelData
            required property int index
            readonly property bool selected: row.index === root.selectedIndex
            width: taskList.width
            height: root.rowHeight
            radius: Style.cornerRadius
            color: row.selected ? Commons.Color.menu.selectedBackground : "transparent"

            PlainText {
              id: idText
              anchors.left: parent.left
              anchors.leftMargin: Style.spacing.controlPaddingX
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(48)
              color: row.selected ? Commons.Color.menu.selectedText : Commons.Color.muted
              text: "#" + row.modelData.id
            }

            PlainText {
              id: priorityText
              anchors.left: idText.right
              anchors.verticalCenter: parent.verticalCenter
              width: Style.space(80)
              font.bold: row.modelData.priority >= root.urgentPriority
              color: row.modelData.priority >= root.urgentPriority ? Commons.Color.urgent
                : (row.selected ? Commons.Color.menu.selectedText : Commons.Color.muted)
              text: root.priorityLabel(row.modelData.priority)
            }

            PlainText {
              id: dueText
              anchors.right: parent.right
              anchors.rightMargin: Style.spacing.controlPaddingX
              anchors.verticalCenter: parent.verticalCenter
              color: root.isOverdue(row.modelData) ? Commons.Color.urgent
                : (row.selected ? Commons.Color.menu.selectedText : Commons.Color.muted)
              text: root.dueLabel(row.modelData)
            }

            PlainText {
              id: targetText
              anchors.right: dueText.left
              anchors.rightMargin: dueText.text !== "" ? Style.spacing.lg : 0
              anchors.verticalCenter: parent.verticalCenter
              width: Math.min(implicitWidth, Style.space(220))
              color: row.modelData.repo !== "" ? Commons.Color.accent
                : (row.selected ? Commons.Color.menu.selectedText : Commons.Color.muted)
              text: row.modelData.repo !== "" ? row.modelData.repo : row.modelData.project
            }

            PlainText {
              anchors.left: priorityText.right
              anchors.right: targetText.left
              anchors.rightMargin: Style.spacing.lg
              anchors.verticalCenter: parent.verticalCenter
              color: row.selected ? Commons.Color.menu.selectedText : Commons.Color.menu.text
              text: row.modelData.title
            }

            MouseArea {
              anchors.fill: parent
              cursorShape: Qt.PointingHandCursor
              onClicked: root.selectedIndex = row.index
              onDoubleClicked: {
                root.selectedIndex = row.index
                root.openDetail()
              }
            }
          }
        }

        Item {
          id: pickPanel
          visible: root.picking
          width: parent.width
          height: Math.max(root.rowHeight, card.listBudget)

          PlainText {
            id: pickTitle
            width: parent.width
            font.pixelSize: Style.font.title
            font.bold: true
            text: strings.t("pick.title").arg(root.pickTaskId)
          }

          PlainText {
            anchors.top: pickTitle.bottom
            anchors.topMargin: Style.spacing.lg
            visible: root.pickOptions.length === 0 && root.pickError === ""
            color: Commons.Color.muted
            text: strings.t("pick.loading")
          }

          ListView {
            id: pickList
            anchors.top: pickTitle.bottom
            anchors.topMargin: Style.spacing.lg
            anchors.bottom: parent.bottom
            width: parent.width
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            model: root.pickOptions
            currentIndex: root.pickIndex
            highlightFollowsCurrentItem: false
            onCurrentIndexChanged: positionViewAtIndex(currentIndex, ListView.Contain)

            delegate: Rectangle {
              id: option
              required property var modelData
              required property int index
              readonly property bool selected: option.index === root.pickIndex
              width: pickList.width
              height: root.rowHeight
              radius: Style.cornerRadius
              color: option.selected ? Commons.Color.menu.selectedBackground : "transparent"

              PlainText {
                id: optionNumber
                anchors.left: parent.left
                anchors.leftMargin: Style.spacing.controlPaddingX
                anchors.verticalCenter: parent.verticalCenter
                width: Style.space(28)
                color: option.selected ? Commons.Color.menu.selectedText : Commons.Color.muted
                text: option.index < 9 ? String(option.index + 1) : ""
              }

              PlainText {
                id: optionCwd
                anchors.right: parent.right
                anchors.rightMargin: Style.spacing.controlPaddingX
                anchors.verticalCenter: parent.verticalCenter
                width: Math.min(implicitWidth, parent.width / 2)
                color: option.selected ? Commons.Color.menu.selectedText : Commons.Color.muted
                text: option.modelData.kind === "auto" ? strings.t("pick.fresh") : option.modelData.cwd
              }

              PlainText {
                anchors.left: optionNumber.right
                anchors.right: optionCwd.left
                anchors.rightMargin: Style.spacing.lg
                anchors.verticalCenter: parent.verticalCenter
                color: option.modelData.kind !== "existing" ? Commons.Color.accent
                  : (option.selected ? Commons.Color.menu.selectedText : Commons.Color.menu.text)
                text: option.modelData.label
              }

              MouseArea {
                anchors.fill: parent
                cursorShape: Qt.PointingHandCursor
                onClicked: root.pickIndex = option.index
                onDoubleClicked: {
                  root.pickIndex = option.index
                  root.runPicked()
                }
              }
            }
          }
        }

        Flickable {
          id: detailFlick
          visible: root.view === "detail" && !root.picking
          width: parent.width
          height: Math.max(root.rowHeight, card.listBudget)
          contentWidth: width
          contentHeight: detailColumn.implicitHeight
          clip: true
          boundsBehavior: Flickable.StopAtBounds

          Column {
            id: detailColumn
            width: detailFlick.width
            spacing: Style.spacing.lg

            PlainText {
              width: parent.width
              wrapMode: Text.Wrap
              font.pixelSize: Style.font.title
              font.bold: true
              text: root.currentTask ? root.currentTask.title : ""
            }

            PlainText {
              width: parent.width
              wrapMode: Text.Wrap
              color: Commons.Color.muted
              text: root.detailMeta
            }

            PlainText {
              visible: root.detail === null && root.detailError === ""
              width: parent.width
              color: Commons.Color.muted
              text: strings.t("detail.loading")
            }

            // Markdown is safe here only because vikunja-tasks show escapes
            // every < and image marker in the description and comments.
            Text {
              visible: root.detail !== null
              width: parent.width
              wrapMode: Text.Wrap
              textFormat: Text.MarkdownText
              color: Commons.Color.menu.text
              linkColor: Commons.Color.accent
              font.family: Style.font.menuFamily
              font.pixelSize: Style.font.body
              text: root.detail ? (root.detail.description || strings.t("detail.noDescription")) : ""
              onLinkActivated: function(link) { root.openLink(link) }
            }

            PlainText {
              visible: root.detail !== null && root.detail.comments.length > 0
              width: parent.width
              font.bold: true
              text: root.detail
                ? strings.tn("detail.comments", root.detail.comments.length).arg(Commons.I18n.formatNumber(root.detail.comments.length))
                : ""
            }

            Repeater {
              model: root.detail ? root.detail.comments : []

              Column {
                id: commentBlock
                required property var modelData
                width: detailColumn.width
                spacing: Style.spacing.sm

                PlainText {
                  width: parent.width
                  color: Commons.Color.muted
                  text: commentBlock.modelData.author + "  ·  " + root.dateTimeLabel(commentBlock.modelData.created)
                }

                Text {
                  width: parent.width
                  wrapMode: Text.Wrap
                  textFormat: Text.MarkdownText
                  color: Commons.Color.menu.text
                  linkColor: Commons.Color.accent
                  font.family: Style.font.menuFamily
                  font.pixelSize: Style.font.body
                  text: commentBlock.modelData.text
                  onLinkActivated: function(link) { root.openLink(link) }
                }
              }
            }
          }
        }

        PlainText {
          id: emptyLine
          visible: root.view === "list" && !root.picking && taskList.count === 0 && root.loadError === ""
          width: parent.width
          color: Commons.Color.muted
          text: root.emptyText
        }

        PlainText {
          id: errorLine
          visible: text !== ""
          width: parent.width
          wrapMode: Text.Wrap
          color: Commons.Color.urgent
          text: root.picking && root.pickError !== "" ? root.pickError
            : root.view === "detail" && root.detailError !== "" ? root.detailError
            : root.loadError
        }

        FontMetrics {
          id: bodyMetrics
          font.family: Style.font.menuFamily
          font.pixelSize: Style.font.body
        }

        PlainText {
          id: hintLine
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
