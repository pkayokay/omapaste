import QtQuick
import Quickshell
import Quickshell.Io
import Quickshell.Wayland
import qs.Commons
import qs.Commons as Omarchy
import qs.Ui
import "History.js" as History
import "Config.js" as Config

// Experimental Quattro-native omapaste bar (bottom cards).
// Summon: omarchy-shell shell summon io.github.pkayokay.omapaste '{}'
// Toggle (Super+Shift+V): omarchy-shell shell toggle io.github.pkayokay.omapaste '{}'
Item {
  id: root

  property var shell: null
  property var manifest: null
  property bool opened: false
  property bool shortcutsOpen: false
  property bool searchOpen: false
  property bool kindEditing: false
  property string kindEditText: ""
  property string filterText: ""
  property int selectedIndex: 0
  property string priorAddress: ""
  property var history: []
  property var pendingPasteArgv: null
  property int pendingTouchIndex: -1
  property var config: Config.normalize(null)
  property bool blockCardDrag: false
  property bool dragPanelHidden: false
  property int dragHistoryIndex: -1
  readonly property int pasteDelayMs: 160

  // GTK parity: src/ui.rs BAR_HEIGHT, CARD_*, SLIDE_PX, ANIM_DURATION.
  readonly property int barHeight: 356
  readonly property int cardWidth: 210
  readonly property int cardHeight: 280
  readonly property int cardHeaderHeight: 48
  readonly property int cardFooterHeight: 36
  readonly property int cardDragThresholdPx: 24
  readonly property int cardListHeight: cardHeight + 16
  readonly property int sideMargin: 18
  readonly property int visibleMargin: 14
  readonly property int slidePx: barHeight + 24
  property real slide: 1.0
  property bool hiding: false
  property var slideDoneCallback: null

  readonly property var activeScreen: Quickshell.screens.length > 0 ? Quickshell.screens[0] : null

  // Quickshell also exports a Color helper (rgba/blend/…); unqualified Color
  // hits that instead of qs.Commons.Color. Use the Omarchy alias for theme tokens.
  property color background: Omarchy.Color.menu.background
  property color foreground: Omarchy.Color.menu.text
  property color border: Omarchy.Color.menu.border
  property color scrim: Omarchy.Color.menu.scrim
  property color accent: Omarchy.Color.menu.selectedText
  property color selectedBackground: Omarchy.Color.menu.selectedBackground
  property color selectedBorder: Omarchy.Color.menu.selectedBorder
  property color selectedText: Omarchy.Color.menu.selectedText
  property color cardBackground: Util.alpha(foreground, 0.04)
  property color cardBorder: Util.alpha(foreground, 0.08)
  property color cardHeaderBackground: Util.alpha(foreground, 0.07)
  property color metaColor: Util.alpha(foreground, 0.70)
  property color selectedHeaderBackground: Util.alpha(foreground, 0.10)
  property string fontFamily: Style.font.menuFamily
  property string monoFamily: Style.font.resolvedFamily

  NumberAnimation {
    id: slideAnim
    target: root
    property: "slide"
    easing.type: Easing.OutQuint
    onStopped: {
      if (root.slideDoneCallback) {
        var cb = root.slideDoneCallback
        root.slideDoneCallback = null
        cb()
      }
    }
  }

  function clipCountLabel() {
    var n = History.visibleHistory(root.history, Date.now() / 1000).length
    return n + " clip" + (n === 1 ? "" : "s")
  }

  function animateSlide(target, onDone) {
    var start = root.slide
    var distance = Math.abs(target - start)
    if (distance < 0.01) {
      root.slide = target
      if (onDone)
        onDone()
      return
    }
    root.slideDoneCallback = onDone || null
    slideAnim.from = start
    slideAnim.to = target
    slideAnim.duration = Math.max(80, Math.round(220 * distance))
    slideAnim.start()
  }

  readonly property string pluginDir: {
    var fromManifest = manifest && manifest.__sourceDir ? String(manifest.__sourceDir) : ""
    if (fromManifest !== "")
      return fromManifest
    var resolved = String(Qt.resolvedUrl("."))
    if (resolved.indexOf("file://") === 0)
      resolved = resolved.substring(7)
    if (resolved.length && resolved.charAt(resolved.length - 1) === "/")
      resolved = resolved.substring(0, resolved.length - 1)
    return resolved
  }
  readonly property string pasteScript: root.pluginDir + "/paste.sh"
  readonly property string historyScript: root.pluginDir + "/history.py"
  readonly property string home: Quickshell.env("HOME") || ""
  readonly property string stateHome: Quickshell.env("XDG_STATE_HOME") || (home + "/.local/state")
  readonly property string configHome: Quickshell.env("XDG_CONFIG_HOME") || (home + "/.config")
  readonly property string historyDbPath: stateHome + "/omapaste/history.sqlite"
  readonly property string historyStagePath: stateHome + "/omapaste/qml-history.stage.json"
  readonly property string historyStampPath: stateHome + "/omapaste/history.sqlite.stamp"
  readonly property string configPath: configHome + "/omapaste/qml-config.json"
  readonly property string imageDir: stateHome + "/omapaste/qml-images"
  readonly property string issuesUrl: "https://github.com/pkayokay/omapaste/issues"
  property bool historyListQueued: false
  property bool historySaveQueued: false

  function pluginId() {
    return (root.manifest && root.manifest.id) || "io.github.pkayokay.omapaste"
  }

  function open(payloadJson) {
    root.filterText = ""
    root.searchOpen = false
    root.selectedIndex = 0
    root.shortcutsOpen = false
    root.kindEditing = false
    root.pendingPasteArgv = null
    root.pendingTouchIndex = -1
    root.blockCardDrag = false
    root.dragPanelHidden = false
    root.dragHistoryIndex = -1
    if (dragAnchor.armed)
      dragAnchor.armed = false
    pasteAfterHideTimer.stop()
    pasteAfterHideTimer.usePasteProc = false
    root.reloadHistory()
    root.opened = true
    root.slide = 1.0
    root.rebuildDisplay()
    priorWindowProc.running = true
    Qt.callLater(function () {
      root.animateSlide(0.0, function () {
        keyCatcher.forceActiveFocus()
      })
    })
  }

  function openSearch(prefix) {
    root.commitKindEditIfNeeded()
    root.searchOpen = true
    root.shortcutsOpen = false
    if (prefix && prefix.length)
      root.filterText = prefix
    root.rebuildDisplay()
    Qt.callLater(function () {
      searchField.forceActiveFocus()
      if (prefix && prefix.length)
        searchField.cursorPosition = searchField.text.length
    })
  }

  function closeSearch() {
    root.searchOpen = false
    root.filterText = ""
    root.rebuildDisplay()
    Qt.callLater(function () {
      keyCatcher.forceActiveFocus()
    })
  }

  function clearSearchFilter() {
    if (!root.filterText.length) {
      root.closeSearch()
      return
    }
    root.setFilter("")
    // ✕ click steals focus; put it back so ← → keep selecting clips.
    Qt.callLater(function () {
      if (root.searchOpen)
        searchField.forceActiveFocus()
    })
  }

  function beginHide(onDone) {
    if (root.hiding)
      return
    root.hiding = true
    root.commitKindEditIfNeeded()
    root.shortcutsOpen = false
    root.searchOpen = false
    root.filterText = ""
    slideAnim.stop()
    root.animateSlide(1.0, function () {
      root.opened = false
      root.hiding = false
      root.slide = 1.0
      if (onDone)
        onDone()
    })
  }

  function close() {
    if (root.hiding)
      return
    if (!root.opened && root.slide >= 0.99)
      return
    root.beginHide(null)
  }

  function dismiss() {
    if (root.hiding)
      return
    if (!root.opened && root.slide >= 0.99)
      return
    root.beginHide(function () {
      if (root.shell && typeof root.shell.hide === "function")
        root.shell.hide(root.pluginId())
      root.applyPendingTouch()
      root.runPendingPaste()
    })
  }

  function applyPendingTouch() {
    if (root.pendingTouchIndex < 0)
      return
    var index = root.pendingTouchIndex
    root.pendingTouchIndex = -1
    root.history = History.touchEntryAt(root.history, index, Date.now() / 1000)
    root.saveHistory()
  }

  function runPendingPaste() {
    if (!root.pendingPasteArgv && !pasteAfterHideTimer.usePasteProc)
      return
    if (root.pendingPasteArgv) {
      pasteAfterHideTimer.argv = root.pendingPasteArgv
      root.pendingPasteArgv = null
    }
    pasteAfterHideTimer.restart()
  }

  function unlinkImagePaths(paths) {
    var safe = History.managedImagePathsOnly(paths, root.imageDir)
    if (!safe || safe.length === 0)
      return
    Quickshell.execDetached(["rm", "-f"].concat(safe))
  }

  function persistHistoryDb(text) {
    historyStageFile.setText(text)
    root.historySaveQueued = true
    historySaveTimer.restart()
  }

  function flushHistoryDb() {
    if (!root.historySaveQueued)
      return
    root.historySaveQueued = false
    Quickshell.execDetached(["chmod", "600", root.historyStagePath])
    Quickshell.execDetached([root.historyScript, "save", root.historyDbPath, root.historyStagePath])
  }

  function toggle() {
    if (root.opened || root.slide < 0.99)
      root.dismiss()
    else
      root.open("{}")
  }

  function loadHistory(raw) {
    root.history = History.parseHistory(raw)
    if (root.opened)
      root.rebuildDisplay()
  }

  function reloadHistory() {
    if (root.historyScript === "/history.py" || root.historyDbPath === "")
      return
    if (historyListProc.running) {
      root.historyListQueued = true
      return
    }
    historyListProc.command = [root.historyScript, "list", root.historyDbPath]
    historyListProc.running = true
  }

  function saveHistory() {
    var now = Date.now() / 1000
    var before = root.history
    var pruned = History.pruneOmapasteImageRefClips(History.visibleHistory(root.history, now))
    var capped = pruned.slice(0, root.config.max_items)
    root.unlinkImagePaths(History.imagePathsRemoved(before, capped))
    root.history = capped
    root.persistHistoryDb(JSON.stringify(capped, null, 2) + "\n")
  }

  function rebuildDisplay() {
    var query = root.searchOpen ? root.filterText : ""
    var rows = History.displayRows(root.history, query, 40, Date.now() / 1000)
    displayModel.clear()
    for (var i = 0; i < rows.length; i++) {
      var row = rows[i]
      displayModel.append({
        entryType: row.entryType,
        fullText: row.fullText,
        previewText: row.previewText,
        path: row.path,
        mime: row.mime,
        hash: row.hash,
        kind: row.kind,
        keepLabel: row.keepLabel,
        charLabel: row.charLabel,
        age: History.ageLabel(row.ts, Date.now() / 1000),
        historyIndex: row.historyIndex
      })
    }
    if (displayModel.count === 0)
      root.selectedIndex = 0
    else if (root.selectedIndex >= displayModel.count)
      root.selectedIndex = displayModel.count - 1
    Qt.callLater(function () {
      if (displayModel.count > 0)
        cardList.positionViewAtIndex(root.selectedIndex, ListView.Contain)
    })
  }

  function setFilter(nextFilter) {
    root.commitKindEditIfNeeded()
    root.filterText = nextFilter
    root.selectedIndex = 0
    root.rebuildDisplay()
  }

  function select(delta) {
    if (displayModel.count === 0)
      return
    root.commitKindEditIfNeeded()
    var next = root.selectedIndex + delta
    if (next < 0 || next >= displayModel.count)
      return
    root.selectedIndex = next
    cardList.positionViewAtIndex(root.selectedIndex, ListView.Contain)
    root.copySelected(false)
  }

  function selectAbsolute(index) {
    if (displayModel.count === 0)
      return
    root.commitKindEditIfNeeded()
    root.selectedIndex = Math.max(0, Math.min(index, displayModel.count - 1))
    cardList.positionViewAtIndex(root.selectedIndex, ListView.Contain)
    root.copySelected(false)
  }

  function currentRow() {
    if (displayModel.count === 0 || root.selectedIndex < 0 || root.selectedIndex >= displayModel.count)
      return null
    return displayModel.get(root.selectedIndex)
  }

  function copyRow(row, reorder, sync) {
    if (!row)
      return
    if (row.entryType === "image") {
      var argv = [root.pasteScript, "copy-image", row.path, row.mime || "image/png", row.hash || ""]
      if (sync)
        Util.execArgv(argv)
      else
        Quickshell.execDetached(argv)
    } else {
      copyTextProc.textContent = row.fullText
      copyTextProc.hash = row.hash || ""
      copyTextProc.command = [root.pasteScript, "copy-text", copyTextProc.hash]
      copyTextProc.stdinEnabled = true
      copyTextProc.running = true
    }
    if (reorder)
      root.pendingTouchIndex = row.historyIndex
  }

  function copySelected(closeAfter, reorder) {
    root.copyRow(root.currentRow(), reorder)
    if (closeAfter)
      root.dismiss()
  }

  function cardDragAllowed() {
    return History.cardDragPrepareAllowed(root.kindEditing, root.blockCardDrag, root.dragPanelHidden)
  }

  function buildDragMime(row) {
    return History.dragMimeData(row.entryType, row.fullText, row.path, Util.fileUrl)
  }

  function hideNowForDrag() {
    root.shortcutsOpen = false
    root.searchOpen = false
    root.filterText = ""
    slideAnim.stop()
    root.slide = 1.0
    root.hiding = false
    root.opened = false
  }

  function reopenAfterDrag() {
    root.opened = true
    root.slide = 1.0
    root.rebuildDisplay()
    Qt.callLater(function () {
      root.animateSlide(0.0, function () {
        keyCatcher.forceActiveFocus()
      })
    })
  }

  function finishCardDrag(cancelled) {
    var hidden = root.dragPanelHidden
    root.dragPanelHidden = false
    dragAnchor.armed = false
    if (cancelled && hidden) {
      root.reopenAfterDrag()
      return
    }
    if (!hidden)
      return
    Util.execArgv([root.pasteScript, "arm-ignore", "", "5"])
    if (root.dragHistoryIndex >= 0) {
      root.pendingTouchIndex = root.dragHistoryIndex
      root.dragHistoryIndex = -1
      root.applyPendingTouch()
    }
    if (root.shell && typeof root.shell.hide === "function")
      root.shell.hide(root.pluginId())
  }

  function beginCardDrag(index, pressX, pressY, cardItem) {
    if (dragAnchor.armed || root.dragPanelHidden)
      return
    if (!root.cardDragAllowed())
      return
    if (index < 0 || index >= displayModel.count)
      return
    var row = displayModel.get(index)
    if (!row)
      return
    if (row.entryType === "image" && !row.path)
      return
    root.selectedIndex = index
    Util.execArgv([root.pasteScript, "arm-ignore", row.hash || "", "15"])
    root.copyRow(row, false, true)
    root.dragHistoryIndex = row.historyIndex
    dragAnchor.mimeData = root.buildDragMime(row)
    var pos = cardItem.mapToItem(dragLayer, 0, 0)
    dragAnchor.x = pos.x
    dragAnchor.y = pos.y
    dragAnchor.width = root.cardWidth
    dragAnchor.height = root.cardHeight
    dragAnchor.hotSpotX = pressX
    dragAnchor.hotSpotY = pressY
    root.dragPanelHidden = true
    dragAnchor.armed = true
    Qt.callLater(function () {
      if (dragAnchor.armed)
        root.hideNowForDrag()
    })
  }

  function pasteSelected() {
    root.pasteIndex(root.selectedIndex)
  }

  function pasteIndex(index) {
    if (index < 0 || index >= displayModel.count)
      return
    var row = displayModel.get(index)
    if (!row)
      return
    var keys = root.config.paste_keys || "auto"
    root.pendingTouchIndex = row.historyIndex
    if (row.entryType === "image") {
      root.pendingPasteArgv = [
        root.pasteScript, "paste-image", row.path, row.mime || "image/png",
        row.hash || "", root.priorAddress, keys
      ]
    } else {
      root.pendingPasteArgv = null
      pasteTextProc.textContent = row.fullText
      pasteTextProc.hash = row.hash || ""
      pasteTextProc.address = root.priorAddress
      pasteTextProc.keys = keys
      pasteAfterHideTimer.usePasteProc = true
    }
    root.dismiss()
  }

  function removeSelected() {
    var row = root.currentRow()
    if (!row)
      return
    var before = root.history
    var keepIndex = root.selectedIndex
    root.history = History.removeEntryAt(root.history, row.historyIndex)
    root.unlinkImagePaths(History.imagePathsRemoved(before, root.history))
    root.saveHistory()
    root.rebuildDisplay()
    if (displayModel.count === 0)
      root.selectedIndex = 0
    else if (keepIndex >= displayModel.count)
      root.selectedIndex = displayModel.count - 1
    else
      root.selectedIndex = keepIndex
  }

  function cycleKeep() {
    var row = root.currentRow()
    if (!row)
      return
    root.history = History.cycleKeepAt(root.history, row.historyIndex, Date.now() / 1000)
    root.saveHistory()
    root.rebuildDisplay()
  }

  function commitKindEdit() {
    if (!root.kindEditing)
      return
    var row = root.currentRow()
    var text = root.kindEditText
    root.kindEditing = false
    root.kindEditText = ""
    if (!row) {
      root.restoreBarKeyFocus()
      return
    }
    root.history = History.renameKindAt(root.history, row.historyIndex, text)
    root.saveHistory()
    root.rebuildDisplay()
    root.restoreBarKeyFocus()
  }

  function commitKindEditIfNeeded() {
    if (root.kindEditing)
      root.commitKindEdit()
  }

  function cancelKindEdit() {
    root.kindEditing = false
    root.kindEditText = ""
    root.restoreBarKeyFocus()
  }

  function restoreBarKeyFocus() {
    Qt.callLater(function () {
      keyCatcher.forceActiveFocus()
    })
  }

  function beginKindEdit() {
    var row = root.currentRow()
    if (!row)
      return
    root.kindEditing = true
    root.kindEditText = row.kind || ""
  }

  function openIssues() {
    Util.execArgv(["xdg-open", root.issuesUrl])
    root.dismiss()
  }

  ListModel {
    id: displayModel
  }

  FileView {
    id: configFile
    path: root.configPath
    watchChanges: true
    atomicWrites: true
    printErrors: false
    onLoaded: root.config = Config.parse(text())
    onLoadFailed: root.config = Config.normalize(null)
    onFileChanged: reload()
  }

  FileView {
    id: historyStageFile
    path: root.historyStagePath
    watchChanges: false
    atomicWrites: true
    printErrors: false
  }

  FileView {
    id: historyStampFile
    path: root.historyStampPath
    watchChanges: true
    atomicWrites: true
    printErrors: false
    onLoaded: root.reloadHistory()
    onLoadFailed: root.reloadHistory()
    onFileChanged: reload()
  }

  Process {
    id: historyListProc
    running: false
    command: []
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: root.loadHistory(text)
    }
    onExited: {
      if (root.historyListQueued) {
        root.historyListQueued = false
        root.reloadHistory()
      }
    }
  }

  Process {
    id: priorWindowProc
    command: ["hyprctl", "activewindow", "-j"]
    running: false
    stdout: StdioCollector {
      waitForEnd: true
      onStreamFinished: {
        try {
          var win = JSON.parse(text)
          root.priorAddress = win && win.address ? String(win.address) : ""
        } catch (e) {
          root.priorAddress = ""
        }
      }
    }
  }

  Process {
    id: copyTextProc
    running: false
    property string textContent: ""
    property string hash: ""
    stdinEnabled: true
    onStarted: {
      write(textContent)
      textContent = ""
      // Close stdin so wl-copy sees EOF.
      stdinEnabled = false
    }
    onExited: stdinEnabled = true
  }

  Process {
    id: pasteTextProc
    running: false
    property string textContent: ""
    property string hash: ""
    property string address: ""
    property string keys: ""
    stdinEnabled: true
    onStarted: {
      write(textContent)
      textContent = ""
      stdinEnabled = false
    }
    onExited: stdinEnabled = true
  }

  Timer {
    id: historySaveTimer
    interval: 40
    repeat: false
    onTriggered: root.flushHistoryDb()
  }

  Timer {
    id: pasteAfterHideTimer
    interval: root.pasteDelayMs
    repeat: false
    property var argv: []
    property bool usePasteProc: false
    onTriggered: {
      if (usePasteProc) {
        pasteTextProc.command = [
          root.pasteScript, "paste-text", pasteTextProc.hash,
          pasteTextProc.address, pasteTextProc.keys
        ]
        pasteTextProc.stdinEnabled = true
        pasteTextProc.running = true
        usePasteProc = false
      } else if (argv.length) {
        Quickshell.execDetached(argv)
      }
      argv = []
    }
  }

  PanelWindow {
    id: panel
    screen: root.activeScreen
    visible: root.opened || root.hiding || root.slide < 0.99
    anchors {
      left: true
      right: true
      bottom: true
    }
    implicitHeight: root.activeScreen ? root.activeScreen.height : (root.slidePx + root.visibleMargin)
    color: "transparent"
    WlrLayershell.namespace: "omapaste"
    WlrLayershell.layer: WlrLayer.Overlay
    WlrLayershell.keyboardFocus: (root.opened && !root.dragPanelHidden)
        ? WlrKeyboardFocus.Exclusive : WlrKeyboardFocus.None
    exclusionMode: ExclusionMode.Ignore

    Keys.onPressed: function (event) {
      if (root.kindEditing) {
        if (event.key === Qt.Key_Escape) {
          root.cancelKindEdit()
          event.accepted = true
        }
        return
      }
      if (event.key === Qt.Key_Escape) {
        if (root.searchOpen)
          return
        if (root.shortcutsOpen) {
          root.shortcutsOpen = false
          event.accepted = true
        } else if (root.opened) {
          root.dismiss()
          event.accepted = true
        }
        return
      }
      // Fallback when focus isn't on keyCatcher (e.g. after clicking a card).
      if (event.key === Qt.Key_Delete) {
        root.removeSelected()
        event.accepted = true
        return
      }
      if (event.key === Qt.Key_Backspace && (!root.searchOpen || root.filterText.length === 0)) {
        root.removeSelected()
        event.accepted = true
      }
    }

    Rectangle {
      anchors.fill: parent
      color: root.scrim
      opacity: (1.0 - root.slide) * 0.5
      MouseArea {
        anchors.fill: parent
        onClicked: {
          if (root.kindEditing)
            root.commitKindEdit()
          else if (root.shortcutsOpen)
            root.shortcutsOpen = false
          else
            root.dismiss()
        }
      }
    }

    Rectangle {
      id: barClipper
      anchors.left: parent.left
      anchors.right: parent.right
      anchors.bottom: parent.bottom
      anchors.leftMargin: root.sideMargin
      anchors.rightMargin: root.sideMargin
      anchors.bottomMargin: root.visibleMargin
      height: root.barHeight
      color: "transparent"
      clip: true
      z: 1

      Rectangle {
        id: bar
        anchors.left: parent.left
        anchors.right: parent.right
        height: root.barHeight
        y: root.slide * root.slidePx
        color: root.background
        border.color: root.border
        border.width: 1
        radius: 0

      Column {
        anchors.fill: parent
        anchors.leftMargin: 16
        anchors.rightMargin: 16
        anchors.topMargin: 12
        anchors.bottomMargin: 12
        spacing: 8

        Row {
          id: headerRow
          width: parent.width
          height: 28
          spacing: 10

          Item {
            width: Math.max(0, headerRow.width - trailingIcons.width - headerRow.spacing)
            height: 28

            Row {
              visible: !root.searchOpen
              width: parent.width
              height: 28
              spacing: 8

              Text {
                text: "History"
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.subtitle
                font.weight: Font.Bold
                anchors.verticalCenter: parent.verticalCenter
              }

              Text {
                text: root.clipCountLabel()
                color: root.metaColor
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                anchors.verticalCenter: parent.verticalCenter
              }
            }

            Rectangle {
              visible: root.searchOpen
              width: parent.width
              height: 28
              color: Util.alpha(root.foreground, 0.04)
              border.color: root.border
              border.width: 1
              radius: 0

              Row {
                anchors.fill: parent
                anchors.leftMargin: 8
                anchors.rightMargin: 8
                spacing: 6

                Item {
                  width: Style.font.iconLarge
                  height: parent.height
                  OpticalGlyph {
                    anchors.centerIn: parent
                    width: Style.font.iconLarge
                    height: Style.font.iconLarge
                    text: "󰍉"
                    fontFamily: root.fontFamily
                    fontSize: Style.font.icon
                    color: root.metaColor
                  }
                }

                Item {
                  width: Math.max(0, parent.width - Style.font.iconLarge - 6)
                  height: parent.height

                  Text {
                    anchors.fill: parent
                    visible: root.filterText.length === 0
                    text: "Search clips"
                    color: root.metaColor
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    verticalAlignment: Text.AlignVCenter
                  }

                  TextInput {
                    id: searchField
                    anchors.fill: parent
                    text: root.filterText
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    clip: true
                    selectByMouse: true
                    verticalAlignment: TextInput.AlignVCenter
                    // Navigation keys must win over TextInput cursor moves (especially when empty).
                    Keys.priority: Keys.BeforeItem
                    onTextChanged: {
                      if (text !== root.filterText)
                        root.setFilter(text)
                    }
                    Keys.onPressed: function (event) {
                      var ctrl = !!(event.modifiers & Qt.ControlModifier)
                      if (event.key === Qt.Key_Escape) {
                        root.closeSearch()
                        event.accepted = true
                      } else if (event.key === Qt.Key_Left) {
                        root.select(-1)
                        event.accepted = true
                      } else if (event.key === Qt.Key_Right) {
                        root.select(1)
                        event.accepted = true
                      } else if (event.key === Qt.Key_Home) {
                        root.selectAbsolute(0)
                        event.accepted = true
                      } else if (event.key === Qt.Key_End) {
                        root.selectAbsolute(displayModel.count - 1)
                        event.accepted = true
                      } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                        root.pasteSelected()
                        event.accepted = true
                      } else if (ctrl && event.key === Qt.Key_K) {
                        root.cycleKeep()
                        event.accepted = true
                      } else if (ctrl && event.key >= Qt.Key_1 && event.key <= Qt.Key_9) {
                        root.pasteIndex(event.key - Qt.Key_1)
                        event.accepted = true
                      } else if (event.key === Qt.Key_Delete) {
                        root.removeSelected()
                        event.accepted = true
                      } else if (event.key === Qt.Key_Backspace && root.filterText.length === 0) {
                        // Empty query: Backspace/Delete-key removes the clip (matches bar mode).
                        root.removeSelected()
                        event.accepted = true
                      }
                      // Backspace with text stays in the field to edit the query.
                    }
                  }
                }
              }
            }
          }

          Row {
            id: trailingIcons
            spacing: 0
            height: 28

            // Same trailing slot: magnifier opens search; ✕ clears query while searching.
            Item {
              width: Style.bar.iconSlot
              height: Style.bar.iconSlot

              Rectangle {
                id: searchOpenBtn
                anchors.fill: parent
                visible: !root.searchOpen
                color: searchOpenMa.containsMouse ? Util.alpha(root.foreground, 0.08) : "transparent"
                radius: 0
                Item {
                  anchors.centerIn: parent
                  width: Style.font.iconLarge
                  height: Style.font.iconLarge
                  OpticalGlyph {
                    anchors.fill: parent
                    text: "󰍉"
                    fontFamily: root.fontFamily
                    fontSize: Style.font.icon
                    color: Util.alpha(root.foreground, searchOpenMa.containsMouse ? 1 : 0.8)
                  }
                }
                MouseArea {
                  id: searchOpenMa
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  z: 1
                  onClicked: root.openSearch("")
                }
              }

              Rectangle {
                id: searchClearBtn
                anchors.fill: parent
                visible: root.searchOpen && root.filterText.length > 0
                color: searchClearMa.containsMouse ? Util.alpha(root.foreground, 0.08) : "transparent"
                radius: 0
                Item {
                  anchors.centerIn: parent
                  width: Style.font.iconLarge
                  height: Style.font.iconLarge
                  OpticalGlyph {
                    anchors.fill: parent
                    text: "󰅖"
                    fontFamily: root.fontFamily
                    fontSize: Style.font.icon
                    color: Util.alpha(root.foreground, searchClearMa.containsMouse ? 1 : 0.8)
                  }
                }
                MouseArea {
                  id: searchClearMa
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  z: 1
                  onClicked: root.clearSearchFilter()
                }
              }
            }

            Rectangle {
              id: shortcutsBtn
              width: Style.bar.iconSlot
              height: Style.bar.iconSlot
              color: shortcutsMa.containsMouse ? Util.alpha(root.foreground, 0.08) : "transparent"
              radius: 0
              Item {
                anchors.centerIn: parent
                width: Style.bar.iconCanvas
                height: Style.bar.iconCanvas
                OpticalGlyph {
                  anchors.fill: parent
                  text: "⌨"
                  fontFamily: root.fontFamily
                  fontSize: Style.bar.iconFont
                  color: Util.alpha(root.foreground, shortcutsMa.containsMouse ? 1 : 0.8)
                }
              }
              MouseArea {
                id: shortcutsMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                z: 1
                onClicked: {
                  root.commitKindEditIfNeeded()
                  root.shortcutsOpen = !root.shortcutsOpen
                }
              }
            }

            Rectangle {
              id: issuesBtn
              width: Style.bar.iconSlot
              height: Style.bar.iconSlot
              color: issuesMa.containsMouse ? Util.alpha(root.foreground, 0.08) : "transparent"
              radius: 0
              Item {
                anchors.centerIn: parent
                width: Style.bar.iconCanvas
                height: Style.bar.iconCanvas
                OpticalGlyph {
                  anchors.fill: parent
                  text: "?"
                  fontFamily: root.fontFamily
                  fontSize: Style.bar.iconFont
                  color: Util.alpha(root.foreground, issuesMa.containsMouse ? 1 : 0.8)
                }
              }
              MouseArea {
                id: issuesMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                z: 1
                onClicked: root.openIssues()
              }
            }
          }
        }

        Item {
          width: parent.width
          height: root.cardListHeight

          Text {
            anchors.centerIn: parent
            visible: displayModel.count === 0
            text: root.filterText.length ? "No matches" : "Copy something. It will show up here."
            color: root.metaColor
            font.family: root.fontFamily
            font.pixelSize: Style.font.subtitle
            horizontalAlignment: Text.AlignHCenter
          }

          ListView {
            id: cardList
            anchors.fill: parent
            visible: displayModel.count > 0
            orientation: ListView.Horizontal
            interactive: !dragAnchor.armed
            clip: true
            spacing: 10
            model: displayModel
            boundsBehavior: Flickable.StopAtBounds

            delegate: Rectangle {
              id: card
              required property int index
              required property string entryType
              required property string previewText
              required property string fullText
              required property string path
              required property string kind
              required property string keepLabel
              required property string charLabel
              required property string age

              readonly property bool selected: index === root.selectedIndex
              readonly property bool editingKind: selected && root.kindEditing
              readonly property color ink: card.selected ? Util.alpha(root.foreground, 0.92) : root.foreground

              width: root.cardWidth
              height: root.cardHeight
              color: card.selected ? root.selectedBackground : root.cardBackground
              border.color: card.selected ? root.selectedBorder : root.cardBorder
              border.width: card.selected ? 2 : 1
              radius: 0
              clip: true

              Column {
                anchors.fill: parent
                spacing: 0

                Rectangle {
                  width: parent.width
                  height: root.cardHeaderHeight
                  color: card.selected ? root.selectedHeaderBackground : root.cardHeaderBackground
                  border.color: Util.alpha(root.foreground, 0.12)
                  border.width: 0
                  Rectangle {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.bottom: parent.bottom
                    height: 1
                    color: card.selected ? Util.alpha(root.foreground, 0.18) : Util.alpha(root.foreground, 0.12)
                  }

                  Column {
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 12
                    anchors.topMargin: 8
                    anchors.bottomMargin: 12
                    spacing: 2

                    Text {
                      visible: !card.editingKind
                      width: parent.width
                      text: card.kind
                      textFormat: Text.PlainText
                      color: card.ink
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.subtitle
                      font.weight: Font.DemiBold
                      elide: Text.ElideRight
                      MouseArea {
                        anchors.fill: parent
                        enabled: card.selected && !card.editingKind
                        // Let the card MouseArea own single-clicks; only steal doubles for rename.
                        propagateComposedEvents: true
                        onPressed: function (mouse) { mouse.accepted = false }
                        onClicked: function (mouse) { mouse.accepted = false }
                        onDoubleClicked: root.beginKindEdit()
                      }
                    }

                    TextInput {
                      visible: card.editingKind
                      width: parent.width
                      text: root.kindEditText
                      color: card.ink
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.subtitle
                      font.weight: Font.DemiBold
                      selectByMouse: true
                      onTextChanged: root.kindEditText = text
                      onVisibleChanged: {
                        if (visible)
                          Qt.callLater(function () { forceActiveFocus() })
                      }
                      Keys.onPressed: function (event) {
                        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                          root.commitKindEdit()
                          event.accepted = true
                        } else if (event.key === Qt.Key_Escape) {
                          root.cancelKindEdit()
                          event.accepted = true
                        }
                      }
                    }

                    Text {
                      width: parent.width
                      text: card.age
                      color: card.selected ? Util.alpha(root.foreground, 0.92) : root.metaColor
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      elide: Text.ElideRight
                    }
                  }
                }

                Item {
                  width: parent.width
                  height: parent.height - root.cardHeaderHeight - root.cardFooterHeight

                  Image {
                    id: previewImage
                    anchors.centerIn: parent
                    visible: card.entryType === "image" && status === Image.Ready
                    width: 190
                    height: 140
                    source: card.entryType === "image" ? Util.fileUrl(card.path) : ""
                    fillMode: Image.PreserveAspectCrop
                    asynchronous: true
                    smooth: true
                    cache: false
                  }

                  Text {
                    anchors.centerIn: parent
                    visible: card.entryType === "image" && previewImage.status !== Image.Ready
                    width: parent.width - 24
                    text: "Image"
                    color: card.ink
                    opacity: 0.7
                    font.family: root.monoFamily
                    font.pixelSize: Style.font.body
                    horizontalAlignment: Text.AlignHCenter
                  }

                  Text {
                    anchors.left: parent.left
                    anchors.right: parent.right
                    anchors.top: parent.top
                    anchors.margins: 10
                    visible: card.entryType !== "image"
                    width: parent.width - 24
                    text: card.previewText
                    textFormat: Text.PlainText
                    color: card.ink
                    font.family: root.monoFamily
                    font.pixelSize: Style.font.body
                    wrapMode: Text.WrapAnywhere
                    elide: Text.ElideRight
                    maximumLineCount: 7
                    lineHeight: 1.2
                  }
                }

                Rectangle {
                  width: parent.width
                  height: root.cardFooterHeight
                  color: "transparent"

                  Text {
                    anchors.centerIn: parent
                    text: card.charLabel
                    textFormat: Text.PlainText
                    color: card.selected ? Util.alpha(root.foreground, 0.92) : root.metaColor
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }
                }
              }

              // One MouseArea owns click + drag threshold. DragHandler fought TextInput
              // focus (search / rename) and ate subsequent card clicks.
              MouseArea {
                id: cardPointer
                anchors.fill: parent
                enabled: !card.editingKind
                z: 10
                hoverEnabled: false
                preventStealing: true
                property real pressX: 0
                property real pressY: 0
                property bool dragStarted: false
                property bool suppressClick: false

                onPressed: function (mouse) {
                  var st = History.cardPointerPressState()
                  pressX = mouse.x
                  pressY = mouse.y
                  dragStarted = st.dragStarted
                  suppressClick = st.suppressClick
                }

                onPositionChanged: function (mouse) {
                  if (!(mouse.buttons & Qt.LeftButton))
                    return
                  var decision = History.cardPointerMoveDecision(
                    mouse.x - pressX, mouse.y - pressY,
                    root.cardDragThresholdPx, root.cardDragAllowed(), dragStarted
                  )
                  if (!decision.startDrag)
                    return
                  dragStarted = true
                  suppressClick = decision.suppressClick
                  root.beginCardDrag(card.index, pressX, pressY, card)
                }

                onClicked: {
                  if (!History.shouldSelectOnCardClick(suppressClick)) {
                    suppressClick = false
                    return
                  }
                  var wasEditing = root.kindEditing
                  root.commitKindEditIfNeeded()
                  if (History.shouldBlockCardDragAfterKindCommit(wasEditing))
                    root.blockCardDrag = true
                  root.selectedIndex = card.index
                  root.copySelected(false)
                  if (History.shouldRestoreBarKeyFocusAfterCardSelect(root.kindEditing))
                    root.restoreBarKeyFocus()
                }

                onDoubleClicked: root.pasteSelected()

                onReleased: {
                  root.blockCardDrag = false
                  dragStarted = false
                }

                onCanceled: {
                  dragStarted = false
                  suppressClick = false
                  root.blockCardDrag = false
                }
              }
            }
          }
        }
      }

      // Shortcuts panel — inside the bar; above the bar is clipped by barClipper.
      Rectangle {
        visible: root.shortcutsOpen
        anchors.top: parent.top
        anchors.topMargin: 48
        anchors.right: parent.right
        anchors.rightMargin: 8
        width: 260
        height: shortcutsCol.implicitHeight + 20
        color: root.background
        border.color: root.border
        border.width: 1
        radius: 0
        z: 30

        Column {
          id: shortcutsCol
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: parent.top
          anchors.margins: 10
          spacing: 4

          Text {
            text: "Shortcuts"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.title
          }
          Repeater {
            model: [
              { key: "← →", action: "Select" },
              { key: "Enter", action: "Paste" },
              { key: "Click", action: "Copy" },
              { key: "Ctrl+C", action: "Copy & close" },
              { key: "Drag", action: "Drop into apps" },
              { key: "Del", action: "Delete" },
              { key: "Ctrl+K", action: "Keep" },
              { key: "Type", action: "Search" },
              { key: "Esc", action: "Close" }
            ]
            delegate: Row {
              required property var modelData
              width: parent.width
              spacing: 20
              Text {
                text: modelData.key
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                width: 64
              }
              Text {
                text: modelData.action
                color: root.foreground
                opacity: 0.85
                font.family: root.fontFamily
                font.pixelSize: Style.font.bodySmall
                width: parent.width - 84
                wrapMode: Text.WordWrap
              }
            }
          }
          Text {
            width: parent.width
            text: "Report issues: " + root.issuesUrl
            color: root.metaColor
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            wrapMode: Text.WordWrap
          }
        }
      }

      Item {
        id: dragLayer
        anchors.fill: parent
        z: 200

        Item {
          id: dragAnchor
          visible: false
          property bool armed: false
          property var mimeData: ({})
          property real hotSpotX: 0
          property real hotSpotY: 0

          Drag.active: armed
          Drag.dragType: Drag.Automatic
          Drag.supportedActions: Qt.CopyAction
          Drag.mimeData: mimeData
          Drag.source: dragAnchor
          Drag.hotSpot.x: hotSpotX
          Drag.hotSpot.y: hotSpotY

          Drag.onDragFinished: function (dropAction) {
            // Wayland often reports IgnoreAction even on a successful drop.
            // GTK reopens only on drag_cancel, not drag_end — stay closed here.
            root.finishCardDrag(false)
          }
        }
      }

      Item {
        id: keyCatcher
        anchors.fill: parent
        z: -2
        focus: true
        Keys.priority: Keys.BeforeItem
      Keys.onPressed: function (event) {
        if (root.kindEditing) {
          if (event.key === Qt.Key_Escape) {
            root.cancelKindEdit()
            event.accepted = true
          }
          return
        }
        if (root.searchOpen)
          return

        var ctrl = !!(event.modifiers & Qt.ControlModifier)

        if (event.key === Qt.Key_Escape) {
          if (root.shortcutsOpen)
            root.shortcutsOpen = false
          else
            root.dismiss()
          event.accepted = true
        } else if (event.key === Qt.Key_Left) {
          root.select(-1)
          event.accepted = true
        } else if (event.key === Qt.Key_Right) {
          root.select(1)
          event.accepted = true
        } else if (event.key === Qt.Key_Home) {
          root.selectAbsolute(0)
          event.accepted = true
        } else if (event.key === Qt.Key_End) {
          root.selectAbsolute(displayModel.count - 1)
          event.accepted = true
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
          root.pasteSelected()
          event.accepted = true
        } else if (ctrl && (event.key === Qt.Key_C)) {
          root.copySelected(true, true)
          event.accepted = true
        } else if (ctrl && (event.key === Qt.Key_K)) {
          root.cycleKeep()
          event.accepted = true
        } else if (ctrl && event.key >= Qt.Key_1 && event.key <= Qt.Key_9) {
          root.pasteIndex(event.key - Qt.Key_1)
          event.accepted = true
        } else if (ctrl && (event.key === Qt.Key_F || event.key === Qt.Key_Slash)) {
          root.openSearch("")
          event.accepted = true
        } else if (event.key === Qt.Key_Slash && !ctrl) {
          root.openSearch("")
          event.accepted = true
        } else if (event.key === Qt.Key_Question || (event.key === Qt.Key_Slash && ctrl)) {
          root.shortcutsOpen = !root.shortcutsOpen
          event.accepted = true
        } else if (event.key === Qt.Key_Delete || event.key === Qt.Key_Backspace) {
          root.removeSelected()
          event.accepted = true
        } else if (!ctrl && event.text && event.text.length === 1 && event.text.charCodeAt(0) >= 32 && event.text.charCodeAt(0) !== 127) {
          root.openSearch(event.text)
          event.accepted = true
        }
      }
      }
    }
  }
}
}
