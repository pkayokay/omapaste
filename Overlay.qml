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
  property bool previewOpen: false
  property bool pinPickerOpen: false
  property var pinPickerEntry: null
  property string pinPickerDeferredImagePath: ""
  property real pinPickerX: 18
  property bool kindEditing: false
  property string kindEditText: ""
  property string filterText: ""
  property int selectedIndex: 0
  // Marked clip keys in paste order. selectedIndex is only the cursor once anything
  // is marked, and marks survive a search that hides their cards.
  property var picks: []
  // Card a Shift range grows from (-1 when none), and what was marked before it.
  property int rangeFrom: -1
  property var rangeBase: []
  property int displayRevision: 0
  property string activeBoard: ""
  property var pinboards: [History.DEFAULT_PINBOARD]
  property string lastPinTarget: History.DEFAULT_PINBOARD
  property bool creatingBoard: false
  property string newBoardText: ""
  property string renamingBoard: ""
  property string renameBoardText: ""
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
  property var borderSpec: Border.surfaceSpec("menu", "border", border, Math.max(1, Style.space(2)))
  property var popupBorderSpec: Border.surfaceSpec("popups", "border", Omarchy.Color.popups.border, Style.normalBorderWidth)
  property color scrim: Omarchy.Color.menu.scrim
  property color accent: Omarchy.Color.accent
  property color selectedBackground: Omarchy.Color.menu.selectedBackground
  property color selectedBorder: Omarchy.Color.menu.selectedBorder.a > 0.01
      ? Omarchy.Color.menu.selectedBorder
      : Util.alpha(accent, 0.70)
  property var selectedCardBorderSpec: Omarchy.Color.menu.selectedBorder.a > 0.01
      ? Border.surfaceSpec("menu", "selected-border", selectedBorder, 2)
      : Border.flat(selectedBorder, 2)
  property var cursorCardBorderSpec: Border.flat(accent, 2)
  property color selectedText: Omarchy.Color.menu.selectedText
  property color cardBackground: Util.alpha(foreground, 0.05)
  property color cardBorder: Util.alpha(foreground, 0.08)
  property var cardBorderSpec: Border.flat(cardBorder, 1)
  property color cardHeaderBackground: Util.alpha(foreground, 0.07)
  property color metaColor: Util.alpha(foreground, 0.70)
  property color selectedHeaderBackground: Util.alpha(selectedText, 0.10)
  property color popupBackground: Util.alpha(Omarchy.Color.popups.background, Math.max(Omarchy.Color.popups.background.a, 0.96))
  // Keep fullscreen scrim under Hyprland's blur ignore_alpha (0.3) so only
  // the bottom bar gets frosted blur while the desktop above stays crisp.
  readonly property real scrimMaxOpacity: scrim.a > 0.25 ? (0.25 / scrim.a) : 1.0
  readonly property int cornerRadius: Style.cornerRadius
  readonly property int cardRadius: cornerRadius > 0
      ? Math.max(4, Math.min(cornerRadius, Math.round(cornerRadius * 0.75)))
      : 0
  readonly property int controlRadius: cornerRadius > 0
      ? Math.max(4, Math.min(Math.floor(Style.bar.iconSlot / 2), Math.round(cornerRadius * 0.5)))
      : 0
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

  function boardClipCount(boardName) {
    var _rev = root.displayRevision
    return History.countForBoard(root.history, boardName, Date.now() / 1000)
  }

  function clipCountLabel() {
    var n = root.boardClipCount(root.activeBoard)
    return n + " clip" + (n === 1 ? "" : "s")
  }

  readonly property var activePreviewRow: {
    var _rev = root.displayRevision
    var idx = root.selectedIndex
    if (!root.previewOpen || displayModel.count === 0 || idx < 0 || idx >= displayModel.count)
      return null
    return displayModel.get(idx)
  }

  function animateSlide(target, onDone) {
    var start = root.slide
    var distance = Math.abs(target - start)
    var durationMs = Style.duration(Math.max(80, Math.round(220 * distance)))
    if (distance < 0.01 || durationMs <= 0) {
      root.slide = target
      if (onDone)
        onDone()
      return
    }
    root.slideDoneCallback = onDone || null
    slideAnim.from = start
    slideAnim.to = target
    slideAnim.duration = durationMs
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
  readonly property string clipboardStagePath: stateHome + "/omapaste/qml-history.overlay-clip.stage.json"
  readonly property string boardsStagePath: stateHome + "/omapaste/qml-history.overlay-boards.stage.json"
  readonly property string historyStampPath: stateHome + "/omapaste/history.sqlite.stamp"
  readonly property string pickerGuardPath: stateHome + "/omapaste/qml-picker-image"
  readonly property string pinboardsPath: stateHome + "/omapaste/pinboards.json"
  readonly property string configPath: configHome + "/omapaste/qml-config.json"
  readonly property string imageDir: stateHome + "/omapaste/qml-images"
  readonly property string issuesUrl: "https://github.com/pkayokay/omapaste/issues"
  property bool historyListQueued: false
  property bool clipboardSaveQueued: false
  property bool boardsSaveQueued: false

  function pluginId() {
    return (root.manifest && root.manifest.id) || "io.github.pkayokay.omapaste"
  }

  function open(payloadJson) {
    root.filterText = ""
    root.searchOpen = false
    root.previewOpen = false
    root.clearPinPicker()
    root.creatingBoard = false
    root.newBoardText = ""
    root.renamingBoard = ""
    root.renameBoardText = ""
    root.selectedIndex = 0
    root.picks = []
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
    root.cancelBoardEdits()
    root.previewOpen = false
    root.clearPinPicker()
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
    root.cancelBoardEdits()
    root.shortcutsOpen = false
    root.previewOpen = false
    root.clearPinPicker()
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
    var scope = (index >= 0 && index < root.history.length && root.history[index] && root.history[index].board)
        ? "boards" : "clipboard"
    root.history = History.touchEntryAt(root.history, index, Date.now() / 1000)
    root.saveHistory(scope)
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

  function writePickerGuardSync(imagePath) {
    var p = String(imagePath || "").trim()
    if (p)
      Util.execArgv(["bash", "-c", "mkdir -p \"$(dirname \"$2\")\" && umask 077 && printf '%s\\n' \"$1\" > \"$2\"", "--", p, root.pickerGuardPath])
    else
      Util.execArgv(["rm", "-f", root.pickerGuardPath])
  }

  function persistHistoryDb(text, scope) {
    if (scope === "boards") {
      boardsStageFile.setText(text)
      root.boardsSaveQueued = true
    } else {
      clipboardStageFile.setText(text)
      root.clipboardSaveQueued = true
    }
    historySaveTimer.restart()
  }

  function flushHistoryDb(pruneAfterPath) {
    var flushClip = root.clipboardSaveQueued
    var flushBoards = root.boardsSaveQueued
    var prunePath = String(pruneAfterPath || "").trim()
    if (!flushClip && !flushBoards && !prunePath)
      return
    root.clipboardSaveQueued = false
    root.boardsSaveQueued = false
    var parts = []
    if (flushClip)
      parts.push("chmod 600 \"$2\" 2>/dev/null || true; \"$1\" save-clipboard \"$4\" \"$2\"")
    if (flushBoards)
      parts.push("chmod 600 \"$3\" 2>/dev/null || true; \"$1\" save-boards \"$4\" \"$3\"")
    if (prunePath)
      parts.push("rm -f \"$5\"; \"$1\" prune-image \"$4\" \"$6\"")
    Quickshell.execDetached([
      "bash", "-c", parts.join("; "), "--",
      root.historyScript, root.clipboardStagePath, root.boardsStagePath,
      root.historyDbPath, root.pickerGuardPath, prunePath
    ])
  }

  function toggle() {
    if (root.opened || root.slide < 0.99)
      root.dismiss()
    else
      root.open("{}")
  }

  function loadHistory(raw) {
    root.history = History.parseHistory(raw)
    root.syncPinboardsFromHistory()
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

  function saveHistory(scope) {
    var now = Date.now() / 1000
    var pruned = History.pruneOmapasteImageRefClips(History.visibleHistory(root.history, now))
    var capped = History.capHistory(pruned, root.config.max_items)
    root.history = capped
    root.persistHistoryDb(JSON.stringify(capped, null, 2) + "\n", scope || "clipboard")
  }

  function commitHistory(nextHistory, scope) {
    root.history = nextHistory
    root.saveHistory(scope || "clipboard")
  }

  function clearPinPicker() {
    var path = root.pinPickerDeferredImagePath
    if (!path && root.pinPickerEntry && root.pinPickerEntry.type === "image")
      path = String(root.pinPickerEntry.path || "")
    root.pinPickerOpen = false
    root.pinPickerEntry = null
    root.pinPickerDeferredImagePath = ""
    if (path) {
      // Flush any queued board/clipboard save before removing guard and pruning in SQLite.
      root.flushHistoryDb(path)
    } else {
      root.writePickerGuardSync("")
    }
  }

  function closePinPicker() {
    root.clearPinPicker()
    if (root.searchOpen) {
      Qt.callLater(function () { searchField.forceActiveFocus() })
    } else {
      root.restoreBarKeyFocus()
    }
  }

  function persistPinboards() {
    pinboardsFile.setText(JSON.stringify(root.pinboards, null, 2) + "\n")
  }

  function syncPinboardsFromHistory() {
    var merged = History.normalizePinboards(root.pinboards, root.history)
    if (JSON.stringify(merged) !== JSON.stringify(root.pinboards))
      root.pinboards = merged
    if (root.activeBoard !== "" && root.pinboards.indexOf(root.activeBoard) < 0)
      root.activeBoard = ""
    if (root.pinboards.length > 0 && root.pinboards.indexOf(root.lastPinTarget) < 0)
      root.lastPinTarget = root.pinboards[0]
  }

  function switchBoard(boardName) {
    root.commitKindEditIfNeeded()
    root.cancelBoardEdits()
    root.clearPinPicker()
    var target = History.normalizeBoardName(boardName)
    if (target !== "" && root.pinboards.indexOf(target) < 0)
      target = ""
    root.activeBoard = target
    if (target !== "")
      root.lastPinTarget = target
    root.selectedIndex = 0
    root.rebuildDisplay()
    if (root.searchOpen) {
      Qt.callLater(function () { searchField.forceActiveFocus() })
    } else {
      root.restoreBarKeyFocus()
    }
  }

  function cycleBoard(delta) {
    var all = [""].concat(root.pinboards)
    if (all.length <= 1)
      return
    var cur = all.indexOf(root.activeBoard)
    if (cur < 0)
      cur = 0
    var next = (cur + delta + all.length) % all.length
    root.switchBoard(all[next])
  }

  function cancelBoardEdits() {
    root.creatingBoard = false
    root.newBoardText = ""
    root.renamingBoard = ""
    root.renameBoardText = ""
  }

  function beginCreateBoard() {
    root.commitKindEditIfNeeded()
    var hadSearch = root.searchOpen || root.filterText.length > 0
    root.searchOpen = false
    root.filterText = ""
    root.shortcutsOpen = false
    root.clearPinPicker()
    root.previewOpen = false
    root.renamingBoard = ""
    root.renameBoardText = ""
    root.creatingBoard = true
    root.newBoardText = ""
    if (hadSearch)
      root.rebuildDisplay()
    Qt.callLater(function () {
      boardTabsRow.forceLayout()
      boardTabsFlick.contentX = Math.max(0, boardTabsFlick.contentWidth - boardTabsFlick.width)
      newBoardField.forceActiveFocus()
    })
  }

  function commitCreateBoard() {
    if (!root.creatingBoard)
      return
    var name = History.normalizeBoardName(root.newBoardText)
    root.creatingBoard = false
    root.newBoardText = ""
    if (!name) {
      root.restoreBarKeyFocus()
      return
    }
    if (root.pinboards.indexOf(name) < 0) {
      root.pinboards = root.pinboards.concat([name])
      root.persistPinboards()
    }
    root.switchBoard(name)
  }

  function cancelCreateBoard() {
    root.creatingBoard = false
    root.newBoardText = ""
    root.restoreBarKeyFocus()
  }

  function beginRenameBoard(name) {
    var target = History.normalizeBoardName(name)
    if (!target)
      return
    root.commitKindEditIfNeeded()
    root.creatingBoard = false
    root.newBoardText = ""
    root.clearPinPicker()
    root.shortcutsOpen = false
    root.previewOpen = false
    root.renamingBoard = target
    root.renameBoardText = target
  }

  function commitRenameBoard() {
    if (!root.renamingBoard)
      return
    var oldName = root.renamingBoard
    var nextName = History.normalizeBoardName(root.renameBoardText)
    root.renamingBoard = ""
    root.renameBoardText = ""
    if (!nextName || nextName === oldName) {
      root.restoreBarKeyFocus()
      return
    }
    var updated = []
    for (var i = 0; i < root.pinboards.length; i++) {
      var b = root.pinboards[i] === oldName ? nextName : root.pinboards[i]
      if (updated.indexOf(b) < 0)
        updated.push(b)
    }
    root.pinboards = updated
    root.persistPinboards()
    root.history = History.renameBoardInHistory(root.history, oldName, nextName)
    root.saveHistory("boards")
    if (root.activeBoard === oldName)
      root.activeBoard = nextName
    if (root.lastPinTarget === oldName)
      root.lastPinTarget = nextName
    root.rebuildDisplay()
    root.restoreBarKeyFocus()
  }

  function cancelRenameBoard() {
    root.renamingBoard = ""
    root.renameBoardText = ""
    root.restoreBarKeyFocus()
  }

  function deleteBoard(name) {
    var target = History.normalizeBoardName(name)
    if (!target)
      return
    root.cancelBoardEdits()
    root.clearPinPicker()
    root.commitHistory(History.removeBoardFromHistory(root.history, target), "boards")
    var nextBoards = []
    for (var i = 0; i < root.pinboards.length; i++) {
      if (root.pinboards[i] !== target)
        nextBoards.push(root.pinboards[i])
    }
    root.pinboards = nextBoards
    root.persistPinboards()
    if (root.activeBoard === target)
      root.activeBoard = ""
    if (root.lastPinTarget === target)
      root.lastPinTarget = nextBoards.length > 0 ? nextBoards[0] : History.DEFAULT_PINBOARD
    root.selectedIndex = 0
    root.rebuildDisplay()
    root.restoreBarKeyFocus()
  }

  function pinTargetBoard() {
    if (root.lastPinTarget && root.pinboards.indexOf(root.lastPinTarget) >= 0)
      return root.lastPinTarget
    if (root.pinboards.length > 0)
      return root.pinboards[0]
    root.pinboards = [History.DEFAULT_PINBOARD]
    root.persistPinboards()
    return History.DEFAULT_PINBOARD
  }

  function togglePinWithImageGuard(row, target) {
    var imgPath = (row && row.entryType === "image" && row.path) ? String(row.path) : ""
    if (imgPath && !root.pinPickerOpen)
      root.writePickerGuardSync(imgPath)
    root.commitHistory(History.togglePinEntry(root.history, row.historyIndex, target, Date.now() / 1000), "boards")
    if (imgPath && !root.pinPickerOpen)
      root.flushHistoryDb(imgPath)
  }

  function togglePinForDisplayIndex(displayIdx, forcePicker) {
    if (displayIdx < 0 || displayIdx >= displayModel.count)
      return
    var row = displayModel.get(displayIdx)
    if (!row)
      return
    root.selectedIndex = displayIdx
    if (root.activeBoard !== "" && !forcePicker) {
      root.togglePinWithImageGuard(row, root.activeBoard)
      root.rebuildDisplay()
      if (root.searchOpen)
        Qt.callLater(function () { searchField.forceActiveFocus() })
      else
        root.restoreBarKeyFocus()
      return
    }
    if (forcePicker || (root.activeBoard === "" && root.pinboards.length > 1)) {
      var srcEntry = (row.historyIndex >= 0 && row.historyIndex < root.history.length)
          ? History.normalizeEntry(root.history[row.historyIndex]) : null
      if (!srcEntry)
        return
      root.shortcutsOpen = false
      root.clearPinPicker()
      root.pinPickerEntry = srcEntry
      if (srcEntry.type === "image" && srcEntry.path) {
        root.pinPickerDeferredImagePath = String(srcEntry.path)
        root.writePickerGuardSync(String(srcEntry.path))
      }
      var item = cardList.itemAtIndex(displayIdx)
      if (item) {
        var mapped = item.mapToItem(bar, item.width - 220, 0)
        root.pinPickerX = Math.max(bar.contentLeftInset, Math.min(bar.width - bar.contentRightInset - 220, mapped.x))
      } else {
        root.pinPickerX = bar.contentLeftInset
      }
      root.pinPickerOpen = true
      if (root.searchOpen)
        Qt.callLater(function () { searchField.forceActiveFocus() })
      else
        root.restoreBarKeyFocus()
      return
    }
    var target = root.pinTargetBoard()
    root.togglePinWithImageGuard(row, target)
    root.lastPinTarget = target
    root.rebuildDisplay()
    if (root.searchOpen)
      Qt.callLater(function () { searchField.forceActiveFocus() })
    else
      root.restoreBarKeyFocus()
  }

  function quickPinSelected() {
    if (displayModel.count === 0)
      return
    var row = root.currentRow()
    if (!row)
      return
    var target = root.activeBoard !== "" ? root.activeBoard : root.pinTargetBoard()
    root.togglePinWithImageGuard(row, target)
    if (root.activeBoard === "")
      root.lastPinTarget = target
    root.rebuildDisplay()
  }

  function togglePinPickerBoard(boardName) {
    var entry = root.pinPickerEntry
    if (!entry) {
      root.closePinPicker()
      return
    }
    var target = History.normalizeBoardName(boardName)
    if (!target)
      return
    var preservePath = entry.type === "image" ? String(entry.path || "") : ""
    if (History.isPinnedTo(root.history, entry, target)) {
      if (preservePath)
        root.pinPickerDeferredImagePath = preservePath
      root.commitHistory(History.unpinEntryFromBoard(root.history, entry, target), "boards")
    } else {
      root.commitHistory(History.pinEntryObjectToBoard(root.history, entry, target, Date.now() / 1000), "boards")
    }
    root.lastPinTarget = target
    root.rebuildDisplay()
  }

  function isPinPickerEntryInBoard(boardName) {
    var _rev = root.displayRevision
    if (!root.pinPickerEntry)
      return false
    return History.isPinnedTo(root.history, root.pinPickerEntry, boardName)
  }

  function togglePreview() {
    if (displayModel.count === 0) {
      root.previewOpen = false
      return
    }
    root.commitKindEditIfNeeded()
    root.shortcutsOpen = false
    root.clearPinPicker()
    root.previewOpen = !root.previewOpen
    if (root.previewOpen && previewTextFlick)
      previewTextFlick.contentY = 0
    root.restoreBarKeyFocus()
  }

  function scrollPreviewBy(deltaY) {
    if (!root.previewOpen || !previewTextFlick || !previewTextFlick.visible)
      return
    var maxY = Math.max(0, previewTextFlick.contentHeight - previewTextFlick.height)
    previewTextFlick.contentY = Math.max(0, Math.min(maxY, previewTextFlick.contentY + deltaY))
  }

  function rebuildDisplay() {
    var query = root.searchOpen ? root.filterText : ""
    var rowLimit = root.activeBoard !== "" ? Math.max(40, root.history.length) : 40
    var rows = History.displayRows(root.history, query, rowLimit, Date.now() / 1000, root.activeBoard)
    displayModel.clear()
    for (var i = 0; i < rows.length; i++) {
      var row = rows[i]
      displayModel.append({
        clipKey: row.clipKey,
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
        board: row.board,
        pinned: row.pinned,
        historyIndex: row.historyIndex
      })
    }
    if (displayModel.count === 0) {
      root.selectedIndex = 0
      root.previewOpen = false
    } else if (root.selectedIndex >= displayModel.count) {
      root.selectedIndex = displayModel.count - 1
    }
    root.rangeFrom = -1
    root.dropMissingPicks()
    root.displayRevision++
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

  function select(delta, extend) {
    var next = root.selectedIndex + delta
    if (next >= 0 && next < displayModel.count)
      root.selectAbsolute(next, extend)
  }

  // Moves the cursor. With extend, also marks everything from where the range started.
  function selectAbsolute(index, extend) {
    if (displayModel.count === 0)
      return
    root.commitKindEditIfNeeded()
    if (!extend) {
      root.rangeFrom = -1
    } else if (root.rangeFrom < 0) {
      root.rangeFrom = root.selectedIndex
      root.rangeBase = root.picks
    }
    root.selectedIndex = Math.max(0, Math.min(index, displayModel.count - 1))
    if (extend)
      root.picks = History.rangePick(root.displayKeys(), root.rangeFrom, root.selectedIndex, root.rangeBase)
    if (root.previewOpen && previewTextFlick)
      previewTextFlick.contentY = 0
    cardList.positionViewAtIndex(root.selectedIndex, ListView.Contain)
    if (extend || !root.picks.length)
      root.copySelected(false)
  }

  function toggleMark() {
    var row = root.currentRow()
    if (!row)
      return
    root.rangeFrom = -1
    root.picks = History.togglePick(root.picks, row.clipKey)
    root.copySelected(false)
  }

  function clearMarks() {
    root.rangeFrom = -1
    root.picks = []
    root.copySelected(false)
  }

  function currentRow() {
    if (displayModel.count === 0 || root.selectedIndex < 0 || root.selectedIndex >= displayModel.count)
      return null
    return displayModel.get(root.selectedIndex)
  }

  function displayKeys() {
    var keys = []
    for (var i = 0; i < displayModel.count; i++)
      keys.push(displayModel.get(i).clipKey)
    return keys
  }

  // Every live clip on this board by key, including ones the search is hiding.
  function boardRowsByKey() {
    var byKey = {}
    History.displayRows(root.history, "", Math.max(1, root.history.length), Date.now() / 1000, root.activeBoard)
      .forEach(function (row) { byKey[row.clipKey] = row })
    return byKey
  }

  // What Enter, Ctrl+C and Delete act on: the marked clips, else the current one.
  function selectedRows() {
    if (!root.picks.length) {
      var row = root.currentRow()
      return row ? [row] : []
    }
    var byKey = root.boardRowsByKey()
    return root.picks.map(function (key) { return byKey[key] }).filter(Boolean)
  }

  // Clips can expire, be deleted, or belong to another board while they are marked.
  function dropMissingPicks() {
    if (!root.picks.length)
      return
    var byKey = root.boardRowsByKey()
    root.picks = root.picks.filter(function (key) { return !!byKey[key] })
  }

  // Shift marks the range from the current card, Ctrl marks or unmarks one card.
  function clickCard(index, modifiers) {
    if (modifiers & Qt.ShiftModifier) {
      root.selectAbsolute(index, true)
    } else if (modifiers & Qt.ControlModifier) {
      // The first Ctrl+click also keeps the card that was already highlighted.
      if (!root.picks.length && index !== root.selectedIndex)
        root.toggleMark()
      root.selectedIndex = index
      root.toggleMark()
    } else {
      root.picks = []
      root.selectAbsolute(index)
    }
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
      root.copyText(row.fullText, row.hash)
    }
    if (reorder)
      root.pendingTouchIndex = row.historyIndex
  }

  function copyText(text, hash) {
    copyTextProc.textContent = text
    copyTextProc.command = [root.pasteScript, "copy-text", hash || ""]
    copyTextProc.stdinEnabled = true
    copyTextProc.running = true
  }

  function copySelected(closeAfter, reorder) {
    var rows = root.selectedRows()
    // One copy can't hold text and images together, so a multi-select copies its text.
    var texts = rows.filter(function (row) { return row.entryType !== "image" })
    if (rows.length > 1 && texts.length)
      root.copyText(History.pasteParts(texts)[0].text, "")
    else
      root.copyRow(rows[rows.length - 1], reorder)
    if (closeAfter)
      root.dismiss()
  }

  function cardDragAllowed() {
    if (root.creatingBoard || root.renamingBoard !== "")
      return false
    return History.cardDragPrepareAllowed(root.kindEditing, root.blockCardDrag, root.dragPanelHidden)
  }

  function buildDragMime(row) {
    return History.dragMimeData(row.entryType, row.fullText, row.path, Util.fileUrl)
  }

  function hideNowForDrag() {
    root.shortcutsOpen = false
    root.previewOpen = false
    root.clearPinPicker()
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
    root.picks = []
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
    var rows = root.selectedRows()
    if (rows.length < 2) {
      root.pasteRow(rows[0])
      return
    }
    root.queueStdinPaste(JSON.stringify(History.pasteParts(rows)),
      ["paste-many", root.priorAddress, root.config.paste_keys || "auto"])
    root.dismiss()
  }

  function queueStdinPaste(text, args) {
    root.pendingPasteArgv = null
    pasteTextProc.textContent = text
    pasteTextProc.command = [root.pasteScript].concat(args)
    pasteAfterHideTimer.usePasteProc = true
  }

  function pasteIndex(index) {
    if (index >= 0 && index < displayModel.count)
      root.pasteRow(displayModel.get(index))
  }

  function pasteRow(row) {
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
      root.queueStdinPaste(row.fullText, ["paste-text", row.hash || "", root.priorAddress, keys])
    }
    root.dismiss()
  }

  function removeSelected() {
    // Never delete a marked clip the search is hiding.
    var visible = root.displayKeys()
    var rows = root.selectedRows().filter(function (row) { return visible.indexOf(row.clipKey) >= 0 })
    if (!rows.length)
      return
    var keepIndex = root.selectedIndex
    var scope = rows[0].board ? "boards" : "clipboard"
    var next = root.history
    // Highest index first so the remaining indices stay valid.
    rows.map(function (row) { return row.historyIndex })
      .sort(function (a, b) { return b - a })
      .forEach(function (index) { next = History.removeEntryAt(next, index) })
    root.commitHistory(next, scope)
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
    var scope = row.board ? "boards" : "clipboard"
    root.history = History.cycleKeepAt(root.history, row.historyIndex, Date.now() / 1000)
    root.saveHistory(scope)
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
    var scope = row.board ? "boards" : "clipboard"
    root.history = History.renameKindAt(root.history, row.historyIndex, text)
    root.saveHistory(scope)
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
    id: pinboardsFile
    path: root.pinboardsPath
    watchChanges: true
    atomicWrites: true
    printErrors: false
    onLoaded: {
      root.pinboards = History.parsePinboards(text(), root.history)
      root.syncPinboardsFromHistory()
    }
    onLoadFailed: {
      root.pinboards = History.normalizePinboards([History.DEFAULT_PINBOARD], root.history)
      root.syncPinboardsFromHistory()
    }
    onFileChanged: reload()
  }

  FileView {
    id: clipboardStageFile
    path: root.clipboardStagePath
    watchChanges: false
    atomicWrites: true
    printErrors: false
  }

  FileView {
    id: boardsStageFile
    path: root.boardsStagePath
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
      if (root.creatingBoard || root.renamingBoard !== "") {
        if (event.key === Qt.Key_Escape) {
          root.cancelBoardEdits()
          root.restoreBarKeyFocus()
          event.accepted = true
        }
        return
      }
      if (event.key === Qt.Key_Escape) {
        if (root.searchOpen)
          return
        if (root.previewOpen) {
          root.previewOpen = false
          event.accepted = true
        } else if (root.pinPickerOpen) {
          root.closePinPicker()
          event.accepted = true
        } else if (root.shortcutsOpen) {
          root.shortcutsOpen = false
          event.accepted = true
        } else if (root.picks.length) {
          root.clearMarks()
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
      }
    }

    Rectangle {
      anchors.fill: parent
      color: root.scrim
      opacity: (1.0 - root.slide) * root.scrimMaxOpacity
      MouseArea {
        anchors.fill: parent
        onClicked: {
          if (root.kindEditing)
            root.commitKindEdit()
          else if (root.creatingBoard)
            root.commitCreateBoard()
          else if (root.renamingBoard !== "")
            root.commitRenameBoard()
          else if (root.previewOpen)
            root.previewOpen = false
          else if (root.pinPickerOpen)
            root.closePinPicker()
          else if (root.shortcutsOpen)
            root.shortcutsOpen = false
          else
            root.dismiss()
        }
      }
    }

    // Paste-style Quick Look preview centered above the bottom bar (Space to toggle).
    BorderSurface {
      id: quickLookCard
      readonly property var row: root.activePreviewRow
      readonly property bool shown: root.previewOpen && row !== null && root.slide < 0.5
      readonly property bool isImage: row !== null && row.entryType === "image"
      readonly property int maxW: Math.max(320, Math.min(1120, panel.width - root.sideMargin * 2))
      readonly property int maxH: Math.max(120, panel.height - root.barHeight - root.visibleMargin - 28)
      readonly property int minH: Math.min(isImage ? 260 : 200, maxH)
      readonly property int targetW: isImage
          ? Math.min(maxW, Math.max(Math.min(460, maxW), (previewFullImage.status === Image.Ready && previewFullImage.implicitWidth > 0)
              ? previewFullImage.implicitWidth + 32 : 760))
          : Math.min(820, maxW)
      readonly property int targetH: isImage
          ? Math.min(maxH, Math.max(minH, (previewFullImage.status === Image.Ready && previewFullImage.implicitHeight > 0)
              ? previewFullImage.implicitHeight + 92 : Math.min(620, maxH)))
          : Math.min(maxH, Math.max(minH, previewFullText.implicitHeight + 116))

      visible: opacity > 0.01 && row !== null
      anchors.horizontalCenter: parent.horizontalCenter
      anchors.bottom: barClipper.top
      anchors.bottomMargin: 14
      width: targetW
      height: targetH
      color: root.popupBackground
      borderSpec: root.borderSpec
      radius: root.cornerRadius
      padding: 14
      z: 20

      opacity: shown ? 1.0 : 0.0
      scale: shown ? 1.0 : 0.97
      Behavior on opacity { NumberAnimation { duration: Style.duration(140); easing.type: Easing.OutCubic } }
      Behavior on scale {
        NumberAnimation {
          duration: Style.duration(140)
          easing.type: Easing.Bezier
          easing.bezierCurve: Style.easeOut
        }
      }

      MouseArea {
        anchors.fill: parent
        onClicked: {}
      }

      Column {
        anchors.fill: parent
        anchors.topMargin: quickLookCard.contentTopInset
        anchors.rightMargin: quickLookCard.contentRightInset
        anchors.bottomMargin: quickLookCard.contentBottomInset
        anchors.leftMargin: quickLookCard.contentLeftInset
        spacing: 10

        Item {
          width: parent.width
          height: 26

          Row {
            id: quickLookHeaderInfo
            anchors.left: parent.left
            anchors.right: quickLookActions.left
            anchors.rightMargin: 10
            anchors.verticalCenter: parent.verticalCenter
            spacing: 8
            clip: true

            Text {
              text: quickLookCard.row ? quickLookCard.row.kind : ""
              textFormat: Text.PlainText
              color: root.foreground
              font.family: root.fontFamily
              font.pixelSize: Style.font.title
              font.weight: Font.Bold
              elide: Text.ElideRight
              width: Math.min(implicitWidth, Math.max(0, quickLookHeaderInfo.width - quickLookMeta.implicitWidth - quickLookHeaderInfo.spacing))
              anchors.verticalCenter: parent.verticalCenter
            }

            Text {
              id: quickLookMeta
              text: {
                if (!quickLookCard.row)
                  return ""
                var parts = []
                if (quickLookCard.row.age)
                  parts.push(quickLookCard.row.age)
                if (quickLookCard.isImage) {
                  if (previewFullImage.status === Image.Ready && previewFullImage.implicitWidth > 0)
                    parts.push(previewFullImage.implicitWidth + "×" + previewFullImage.implicitHeight)
                } else if (quickLookCard.row.charLabel) {
                  parts.push(quickLookCard.row.charLabel)
                }
                return parts.join("  ·  ")
              }
              textFormat: Text.PlainText
              color: root.metaColor
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              anchors.verticalCenter: parent.verticalCenter
            }
          }

          Row {
            id: quickLookActions
            anchors.right: parent.right
            anchors.verticalCenter: parent.verticalCenter
            spacing: 4

            Rectangle {
              width: 26
              height: 26
              radius: root.controlRadius
              color: qlPinMa.containsMouse ? Style.hoverFillFor(root.foreground, root.accent) : "transparent"
              Behavior on color { ColorAnimation { duration: Style.duration(60) } }
              OpticalGlyph {
                anchors.centerIn: parent
                width: 16
                height: 16
                text: "󰐃"
                fontFamily: root.fontFamily
                fontSize: Style.font.icon
                color: (quickLookCard.row && quickLookCard.row.pinned)
                    ? root.accent
                    : Util.alpha(root.foreground, qlPinMa.containsMouse ? 0.90 : 0.42)
              }
              MouseArea {
                id: qlPinMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: root.quickPinSelected()
              }
            }

            Rectangle {
              width: 26
              height: 26
              radius: root.controlRadius
              color: qlCloseMa.containsMouse ? Style.hoverFillFor(root.foreground, root.accent) : "transparent"
              Behavior on color { ColorAnimation { duration: Style.duration(60) } }
              OpticalGlyph {
                anchors.centerIn: parent
                width: 16
                height: 16
                text: "󰅖"
                fontFamily: root.fontFamily
                fontSize: Style.font.icon
                color: Util.alpha(root.foreground, qlCloseMa.containsMouse ? 1 : 0.75)
              }
              MouseArea {
                id: qlCloseMa
                anchors.fill: parent
                hoverEnabled: true
                cursorShape: Qt.PointingHandCursor
                onClicked: {
                  root.previewOpen = false
                  root.restoreBarKeyFocus()
                }
              }
            }
          }
        }

        Rectangle {
          width: parent.width
          height: 1
          color: Util.alpha(root.foreground, 0.12)
        }

        Item {
          width: parent.width
          height: Math.max(80, parent.height - 26 - 1 - 18 - 30)
          clip: true

          Rectangle {
            anchors.fill: parent
            visible: quickLookCard.isImage
            color: Util.alpha(root.foreground, 0.03)
            radius: root.cardRadius

            Image {
              id: previewFullImage
              anchors.fill: parent
              anchors.margins: 8
              visible: quickLookCard.isImage && status === Image.Ready
              source: quickLookCard.isImage ? Util.fileUrl(quickLookCard.row.path) : ""
              fillMode: Image.PreserveAspectFit
              asynchronous: true
              smooth: true
              cache: false
            }

            Text {
              anchors.centerIn: parent
              visible: quickLookCard.isImage && previewFullImage.status !== Image.Ready
              text: "Loading image..."
              color: root.metaColor
              font.family: root.fontFamily
              font.pixelSize: Style.font.body
            }
          }

          Flickable {
            id: previewTextFlick
            anchors.fill: parent
            visible: !quickLookCard.isImage
            clip: true
            boundsBehavior: Flickable.StopAtBounds
            contentWidth: width
            contentHeight: previewFullText.implicitHeight

            WheelHandler {
              acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
              target: null
              onWheel: function (event) { Util.wheelScroll(previewTextFlick, event, Style.font.body * 5) }
            }

            Text {
              id: previewFullText
              width: previewTextFlick.width
              text: (quickLookCard.row && !quickLookCard.isImage) ? quickLookCard.row.fullText : ""
              textFormat: Text.PlainText
              color: root.foreground
              font.family: root.monoFamily
              font.pixelSize: Style.font.subtitle
              wrapMode: Text.Wrap
              lineHeight: 1.32
            }
          }
        }

        Text {
          width: parent.width
          height: 18
          text: "← → navigate   ·   Enter paste   ·   Ctrl+P pin   ·   Space / Esc close"
          textFormat: Text.PlainText
          color: root.metaColor
          font.family: root.fontFamily
          font.pixelSize: Style.font.caption
          verticalAlignment: Text.AlignVCenter
          elide: Text.ElideRight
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

      BorderSurface {
        id: bar
        anchors.left: parent.left
        anchors.right: parent.right
        height: root.barHeight
        y: root.slide * root.slidePx
        color: root.background
        borderSpec: root.borderSpec
        radius: root.cornerRadius
        topPadding: 12
        bottomPadding: 12
        leftPadding: 16
        rightPadding: 16

      Column {
        anchors.fill: parent
        anchors.topMargin: bar.contentTopInset
        anchors.rightMargin: bar.contentRightInset
        anchors.bottomMargin: bar.contentBottomInset
        anchors.leftMargin: bar.contentLeftInset
        spacing: 8

        Row {
          id: headerRow
          width: parent.width
          height: 28
          spacing: 10

          Item {
            width: Math.max(0, headerRow.width - trailingIcons.width - headerRow.spacing)
            height: 28

            Flickable {
              id: boardTabsFlick
              visible: !root.searchOpen
              width: parent.width
              height: 28
              clip: true
              interactive: contentWidth > width
              contentWidth: boardTabsRow.implicitWidth
              contentHeight: 28
              boundsBehavior: Flickable.StopAtBounds

              Row {
                id: boardTabsRow
                height: 28
                spacing: 4

                // Main Clipboard History tab
                Rectangle {
                  id: clipboardTab
                  readonly property bool active: root.activeBoard === ""
                  height: 28
                  width: clipboardTabRow.implicitWidth + 18
                  radius: root.controlRadius
                  color: active
                      ? root.selectedBackground
                      : (clipboardTabMa.containsMouse ? Style.hoverFillFor(root.foreground, root.accent) : "transparent")
                  Behavior on color { ColorAnimation { duration: Style.duration(60) } }

                  Row {
                    id: clipboardTabRow
                    anchors.centerIn: parent
                    spacing: 6

                    Text {
                      text: "Clipboard"
                      textFormat: Text.PlainText
                      color: clipboardTab.active ? root.selectedText : root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.subtitle
                      font.weight: clipboardTab.active ? Font.Bold : Font.Medium
                      anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                      text: String(root.boardClipCount(""))
                      textFormat: Text.PlainText
                      color: clipboardTab.active ? Util.alpha(root.selectedText, 0.80) : root.metaColor
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      anchors.verticalCenter: parent.verticalCenter
                    }
                  }

                  MouseArea {
                    id: clipboardTabMa
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.switchBoard("")
                  }
                }

                // Custom Pinboards (Pinned, Work, Snippets, ...)
                Repeater {
                  model: root.pinboards
                  delegate: Rectangle {
                    id: boardTab
                    required property string modelData
                    readonly property bool active: root.activeBoard === modelData
                    readonly property bool renaming: root.renamingBoard === modelData
                    readonly property bool showDelete: active && !renaming && (boardTabHover.hovered || deleteBoardMa.containsMouse)
                    height: 28
                    width: renaming ? 132 : (boardTabRow.implicitWidth + (showDelete ? 30 : 18))
                    radius: root.controlRadius
                    color: active
                        ? root.selectedBackground
                        : (boardTabHover.hovered ? Style.hoverFillFor(root.foreground, root.accent) : "transparent")
                    Behavior on color { ColorAnimation { duration: Style.duration(60) } }

                    HoverHandler { id: boardTabHover }

                    MouseArea {
                      id: boardTabMa
                      anchors.fill: parent
                      visible: !boardTab.renaming
                      cursorShape: Qt.PointingHandCursor
                      z: 0
                      onClicked: root.switchBoard(boardTab.modelData)
                      onDoubleClicked: root.beginRenameBoard(boardTab.modelData)
                    }

                    Row {
                      id: boardTabRow
                      visible: !boardTab.renaming
                      anchors.verticalCenter: parent.verticalCenter
                      anchors.left: parent.left
                      anchors.leftMargin: 9
                      spacing: 5
                      z: 1

                      OpticalGlyph {
                        width: 12
                        height: 12
                        text: "󰐃"
                        fontFamily: root.fontFamily
                        fontSize: Style.font.iconSmall
                        color: boardTab.active ? root.accent : root.metaColor
                        anchors.verticalCenter: parent.verticalCenter
                      }

                      Text {
                        text: boardTab.modelData
                        textFormat: Text.PlainText
                        color: boardTab.active ? root.selectedText : root.foreground
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.subtitle
                        font.weight: boardTab.active ? Font.Bold : Font.Medium
                        anchors.verticalCenter: parent.verticalCenter
                      }

                      Text {
                        text: String(root.boardClipCount(boardTab.modelData))
                        textFormat: Text.PlainText
                        color: boardTab.active ? Util.alpha(root.selectedText, 0.80) : root.metaColor
                        font.family: root.fontFamily
                        font.pixelSize: Style.font.bodySmall
                        anchors.verticalCenter: parent.verticalCenter
                      }
                    }

                    // Sibling above boardTabMa so clicking delete is never intercepted by tab selection.
                    Item {
                      visible: boardTab.showDelete
                      anchors.right: parent.right
                      anchors.rightMargin: 6
                      anchors.verticalCenter: parent.verticalCenter
                      width: 16
                      height: 16
                      z: 2

                      OpticalGlyph {
                        anchors.centerIn: parent
                        width: 12
                        height: 12
                        text: "󰅖"
                        fontFamily: root.fontFamily
                        fontSize: Style.font.caption
                        color: deleteBoardMa.containsMouse ? Omarchy.Color.urgent : root.metaColor
                      }

                      MouseArea {
                        id: deleteBoardMa
                        anchors.fill: parent
                        hoverEnabled: true
                        cursorShape: Qt.PointingHandCursor
                        onClicked: root.deleteBoard(boardTab.modelData)
                      }
                    }

                    TextInput {
                      visible: boardTab.renaming
                      anchors.fill: parent
                      anchors.leftMargin: 8
                      anchors.rightMargin: 8
                      text: root.renameBoardText
                      color: root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      verticalAlignment: TextInput.AlignVCenter
                      clip: true
                      selectByMouse: true
                      z: 3
                      onTextChanged: root.renameBoardText = text
                      onVisibleChanged: {
                        if (visible)
                          Qt.callLater(function () { forceActiveFocus(); selectAll() })
                      }
                      Keys.onPressed: function (event) {
                        if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                          root.commitRenameBoard()
                          event.accepted = true
                        } else if (event.key === Qt.Key_Escape) {
                          root.cancelRenameBoard()
                          event.accepted = true
                        }
                      }
                    }
                  }
                }

                // Inline new-pinboard input or "+" button
                BorderSurface {
                  visible: root.creatingBoard
                  width: 138
                  height: 28
                  radius: root.controlRadius
                  color: Style.controlFill(true, false, root.foreground, root.accent)
                  borderSpec: Border.controlSpec("focus", root.foreground, root.accent)

                  Text {
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 8
                    visible: root.newBoardText.length === 0
                    text: "New board..."
                    color: root.metaColor
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    verticalAlignment: Text.AlignVCenter
                  }

                  TextInput {
                    id: newBoardField
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 8
                    text: root.newBoardText
                    color: root.foreground
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.body
                    verticalAlignment: TextInput.AlignVCenter
                    clip: true
                    selectByMouse: true
                    onTextChanged: root.newBoardText = text
                    Keys.onPressed: function (event) {
                      if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                        root.commitCreateBoard()
                        event.accepted = true
                      } else if (event.key === Qt.Key_Escape) {
                        root.cancelCreateBoard()
                        event.accepted = true
                      }
                    }
                  }
                }

                Rectangle {
                  visible: !root.creatingBoard
                  width: 28
                  height: 28
                  radius: root.controlRadius
                  color: addBoardMa.containsMouse ? Style.hoverFillFor(root.foreground, root.accent) : "transparent"
                  Behavior on color { ColorAnimation { duration: Style.duration(60) } }

                  OpticalGlyph {
                    anchors.centerIn: parent
                    width: 16
                    height: 16
                    text: "󰐕"
                    fontFamily: root.fontFamily
                    fontSize: Style.font.icon
                    color: Util.alpha(root.foreground, addBoardMa.containsMouse ? 1 : 0.72)
                  }

                  MouseArea {
                    id: addBoardMa
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.beginCreateBoard()
                  }
                }
              }
            }

            BorderSurface {
              visible: root.searchOpen
              width: parent.width
              height: 28
              color: Style.controlFill(searchField.activeFocus, false, root.foreground, root.accent)
              borderSpec: Border.controlSpec(searchField.activeFocus ? "focus" : "normal", root.foreground, root.accent)
              radius: root.controlRadius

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
                    text: "Search " + (root.activeBoard || "Clipboard")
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
                      var shift = !!(event.modifiers & Qt.ShiftModifier)
                      if (event.key === Qt.Key_Escape) {
                        if (root.pinPickerOpen)
                          root.closePinPicker()
                        else
                          root.closeSearch()
                        event.accepted = true
                      } else if (event.key === Qt.Key_Left) {
                        root.select(-1, shift)
                        event.accepted = true
                      } else if (event.key === Qt.Key_Right) {
                        root.select(1, shift)
                        event.accepted = true
                      } else if (event.key === Qt.Key_Home) {
                        root.selectAbsolute(0, shift)
                        event.accepted = true
                      } else if (event.key === Qt.Key_End) {
                        root.selectAbsolute(displayModel.count - 1, shift)
                        event.accepted = true
                      } else if (event.key === Qt.Key_Down) {
                        if (!event.isAutoRepeat)
                          root.toggleMark()
                        event.accepted = true
                      } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
                        root.pasteSelected()
                        event.accepted = true
                      } else if (ctrl && event.key === Qt.Key_K) {
                        root.cycleKeep()
                        event.accepted = true
                      } else if (ctrl && event.key === Qt.Key_P) {
                        if (shift)
                          root.togglePinForDisplayIndex(root.selectedIndex, true)
                        else
                          root.quickPinSelected()
                        event.accepted = true
                      } else if (event.key === Qt.Key_Tab) {
                        root.cycleBoard(1)
                        event.accepted = true
                      } else if (event.key === Qt.Key_Backtab) {
                        root.cycleBoard(-1)
                        event.accepted = true
                      } else if (ctrl && event.key >= Qt.Key_1 && event.key <= Qt.Key_9) {
                        root.pasteIndex(event.key - Qt.Key_1)
                        event.accepted = true
                      } else if (event.key === Qt.Key_Delete) {
                        root.removeSelected()
                        event.accepted = true
                      } else if (event.key === Qt.Key_Backspace && root.filterText.length === 0) {
                        // Never delete clips on Backspace when clearing a search query.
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

            // Marks can be scrolled away or hidden by a search, so always show how many there are.
            Text {
              visible: root.picks.length > 0
              height: parent.height
              rightPadding: 8
              text: root.picks.length + " selected"
              textFormat: Text.PlainText
              color: root.accent
              font.family: root.fontFamily
              font.pixelSize: Style.font.bodySmall
              verticalAlignment: Text.AlignVCenter
            }

            // Same trailing slot: magnifier opens search; ✕ clears query while searching.
            Item {
              width: Style.bar.iconSlot
              height: Style.bar.iconSlot

              Rectangle {
                id: searchOpenBtn
                anchors.fill: parent
                visible: !root.searchOpen
                color: searchOpenMa.containsMouse ? Style.hoverFillFor(root.foreground, root.accent) : "transparent"
                radius: root.controlRadius
                Behavior on color { ColorAnimation { duration: Style.duration(60) } }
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
                color: searchClearMa.containsMouse ? Style.hoverFillFor(root.foreground, root.accent) : "transparent"
                radius: root.controlRadius
                Behavior on color { ColorAnimation { duration: Style.duration(60) } }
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
              color: shortcutsMa.containsMouse ? Style.hoverFillFor(root.foreground, root.accent) : "transparent"
              radius: root.controlRadius
              Behavior on color { ColorAnimation { duration: Style.duration(60) } }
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
              color: issuesMa.containsMouse ? Style.hoverFillFor(root.foreground, root.accent) : "transparent"
              radius: root.controlRadius
              Behavior on color { ColorAnimation { duration: Style.duration(60) } }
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
          height: Math.max(root.cardHeight, parent.height - headerRow.height - parent.spacing)

          Text {
            anchors.centerIn: parent
            visible: displayModel.count === 0
            text: root.filterText.length
                ? "No matches"
                : (root.activeBoard !== ""
                    ? ("No clips in " + root.activeBoard + ". Press Ctrl+P on a clip to pin it here.")
                    : "Copy something. It will show up here.")
            textFormat: Text.PlainText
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

            delegate: BorderSurface {
              id: card
              required property int index
              required property string clipKey
              required property string entryType
              required property string previewText
              required property string fullText
              required property string path
              required property string kind
              required property string keepLabel
              required property string charLabel
              required property string age
              required property string board
              required property bool pinned

              readonly property bool current: index === root.selectedIndex
              readonly property int pickIndex: root.picks.indexOf(clipKey)
              readonly property bool selected: root.picks.length ? pickIndex >= 0 : current
              readonly property bool editingKind: current && root.kindEditing
              readonly property color titleInk: card.selected ? root.selectedText : root.foreground
              readonly property color ink: card.selected ? root.foreground : Util.alpha(root.foreground, 0.92)
              readonly property real contentInset: 2
              readonly property real innerHeaderRadius: Math.max(0, root.cardRadius - Math.max(borderTop, borderLeft))

              width: root.cardWidth
              height: root.cardHeight
              color: card.selected ? root.selectedBackground : root.cardBackground
              // Marked cards are filled, so the cursor needs a border that stands out on its own.
              borderSpec: !card.current ? root.cardBorderSpec
                  : root.picks.length ? root.cursorCardBorderSpec : root.selectedCardBorderSpec
              radius: root.cardRadius
              clip: true

              HoverHandler { id: cardHover }

              // Header background sits inside the card's active border while text
              // uses a constant contentInset so moving selection never shifts or re-wraps text.
              Rectangle {
                anchors.top: parent.top
                anchors.left: parent.left
                anchors.right: parent.right
                anchors.topMargin: card.borderTop
                anchors.leftMargin: card.borderLeft
                anchors.rightMargin: card.borderRight
                height: Math.max(0, root.cardHeaderHeight - card.borderTop)
                color: card.selected ? root.selectedHeaderBackground : root.cardHeaderBackground
                topLeftRadius: card.innerHeaderRadius
                topRightRadius: card.innerHeaderRadius
                bottomLeftRadius: 0
                bottomRightRadius: 0
                Rectangle {
                  anchors.left: parent.left
                  anchors.right: parent.right
                  anchors.bottom: parent.bottom
                  height: 1
                  color: card.selected ? Util.alpha(root.selectedText, 0.20) : Util.alpha(root.foreground, 0.12)
                }
              }

              Column {
                anchors.fill: parent
                anchors.margins: card.contentInset
                spacing: 0

                Item {
                  width: parent.width
                  height: root.cardHeaderHeight - card.contentInset

                  Column {
                    anchors.fill: parent
                    anchors.leftMargin: 12
                    anchors.rightMargin: 34
                    anchors.topMargin: 6
                    anchors.bottomMargin: 10
                    spacing: 2

                    Text {
                      visible: !card.editingKind
                      width: parent.width
                      text: card.kind
                      textFormat: Text.PlainText
                      color: card.titleInk
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.subtitle
                      font.weight: Font.DemiBold
                      elide: Text.ElideRight
                      MouseArea {
                        anchors.fill: parent
                        enabled: card.current && !card.editingKind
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
                      color: card.titleInk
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
                      textFormat: Text.PlainText
                      color: card.selected ? Util.alpha(root.foreground, 0.85) : root.metaColor
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      elide: Text.ElideRight
                    }
                  }
                }

                Item {
                  width: parent.width
                  height: parent.height - (root.cardHeaderHeight - card.contentInset) - (root.cardFooterHeight - card.contentInset)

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
                  height: root.cardFooterHeight - card.contentInset
                  color: "transparent"

                  Text {
                    anchors.centerIn: parent
                    text: card.charLabel
                    textFormat: Text.PlainText
                    color: card.selected ? Util.alpha(root.foreground, 0.92) : root.metaColor
                    font.family: root.fontFamily
                    font.pixelSize: Style.font.bodySmall
                  }

                  // Paste order of a marked card.
                  Rectangle {
                    visible: card.pickIndex >= 0
                    anchors.right: parent.right
                    anchors.rightMargin: 8
                    anchors.verticalCenter: parent.verticalCenter
                    width: Math.max(height, pickLabel.implicitWidth + 10)
                    height: 20
                    radius: root.controlRadius
                    color: root.accent

                    Text {
                      id: pickLabel
                      anchors.centerIn: parent
                      text: String(card.pickIndex + 1)
                      textFormat: Text.PlainText
                      color: root.background
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.bodySmall
                      font.weight: Font.Bold
                    }
                  }
                }
              }

              // Card pin button sits above cardPointer so clicks toggle pin without triggering drag/paste.
              Rectangle {
                id: cardPinBtn
                visible: !card.editingKind && (card.pinned || card.selected || card.current || cardHover.hovered)
                anchors.top: parent.top
                anchors.right: parent.right
                anchors.topMargin: 8
                anchors.rightMargin: 8
                width: 22
                height: 22
                radius: root.controlRadius
                color: cardPinMa.containsMouse ? Style.hoverFillFor(root.foreground, root.accent) : "transparent"
                z: 20

                OpticalGlyph {
                  anchors.centerIn: parent
                  width: 13
                  height: 13
                  text: "󰐃"
                  fontFamily: root.fontFamily
                  fontSize: Style.font.iconSmall
                  color: card.pinned
                      ? root.accent
                      : Util.alpha(root.foreground, cardPinMa.containsMouse ? 0.90 : 0.36)
                }

                MouseArea {
                  id: cardPinMa
                  anchors.fill: parent
                  hoverEnabled: true
                  cursorShape: Qt.PointingHandCursor
                  onClicked: root.togglePinForDisplayIndex(card.index, false)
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

                onClicked: function (mouse) {
                  if (!History.shouldSelectOnCardClick(suppressClick)) {
                    suppressClick = false
                    return
                  }
                  var wasEditing = root.kindEditing
                  root.commitKindEditIfNeeded()
                  if (History.shouldBlockCardDragAfterKindCommit(wasEditing))
                    root.blockCardDrag = true
                  root.clickCard(card.index, mouse.modifiers)
                  // The bar ignores keys while search is open, so Enter needs the field focused.
                  if (root.searchOpen)
                    Qt.callLater(function () { searchField.forceActiveFocus() })
                  else if (History.shouldRestoreBarKeyFocusAfterCardSelect(root.kindEditing))
                    root.restoreBarKeyFocus()
                }

                onDoubleClicked: function (mouse) {
                  // Two quick Shift/Ctrl clicks on one card are still picks, not a paste.
                  if (mouse.modifiers & (Qt.ShiftModifier | Qt.ControlModifier))
                    root.clickCard(card.index, mouse.modifiers)
                  else
                    root.pasteSelected()
                }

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

      // Pinboard picker popover (when pinning with multiple pinboards or Ctrl+Shift+P).
      BorderSurface {
        id: pinPickerPopup
        readonly property int maxBoardListHeight: Math.max(56, root.barHeight - bar.contentTopInset - bar.contentBottomInset - headerRow.height - 96)
        visible: root.pinPickerOpen
        anchors.top: parent.top
        anchors.topMargin: bar.contentTopInset + headerRow.height + 8
        x: Math.max(bar.contentLeftInset, Math.min(bar.width - bar.contentRightInset - width, root.pinPickerX))
        width: 220
        height: pinPickerCol.implicitHeight + contentTopInset + contentBottomInset
        color: root.popupBackground
        borderSpec: root.popupBorderSpec
        radius: root.cardRadius
        padding: 8
        z: 35

        MouseArea { anchors.fill: parent; onClicked: {} }

        Column {
          id: pinPickerCol
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: parent.top
          anchors.topMargin: pinPickerPopup.contentTopInset
          anchors.rightMargin: pinPickerPopup.contentRightInset
          anchors.leftMargin: pinPickerPopup.contentLeftInset
          spacing: 3

          Text {
            text: "Pin to board"
            textFormat: Text.PlainText
            color: root.metaColor
            font.family: root.fontFamily
            font.pixelSize: Style.font.bodySmall
            font.weight: Font.DemiBold
            leftPadding: 6
            bottomPadding: 3
          }

          Flickable {
            id: pinPickerListFlick
            width: pinPickerCol.width
            height: Math.min(pinPickerListCol.implicitHeight, pinPickerPopup.maxBoardListHeight)
            clip: true
            interactive: contentHeight > height
            contentWidth: width
            contentHeight: pinPickerListCol.implicitHeight
            boundsBehavior: Flickable.StopAtBounds

            WheelHandler {
              acceptedDevices: PointerDevice.Mouse | PointerDevice.TouchPad
              target: null
              onWheel: function (event) { Util.wheelScroll(pinPickerListFlick, event, 84) }
            }

            Column {
              id: pinPickerListCol
              width: pinPickerListFlick.width
              spacing: 3

              Repeater {
                model: root.pinboards
                delegate: Rectangle {
                  required property string modelData
                  readonly property bool checked: root.isPinPickerEntryInBoard(modelData)
                  width: pinPickerListCol.width
                  height: 28
                  radius: root.controlRadius
                  color: pickMa.containsMouse ? Style.hoverFillFor(root.foreground, root.accent) : "transparent"

                  Row {
                    anchors.fill: parent
                    anchors.leftMargin: 8
                    anchors.rightMargin: 8
                    spacing: 8

                    OpticalGlyph {
                      width: 14
                      height: 14
                      text: checked ? "󰄬" : "󰐃"
                      fontFamily: root.fontFamily
                      fontSize: Style.font.iconSmall
                      color: checked ? root.accent : Util.alpha(root.foreground, 0.36)
                      anchors.verticalCenter: parent.verticalCenter
                    }

                    Text {
                      text: modelData
                      textFormat: Text.PlainText
                      color: checked ? root.selectedText : root.foreground
                      font.family: root.fontFamily
                      font.pixelSize: Style.font.body
                      elide: Text.ElideRight
                      width: parent.width - 22
                      anchors.verticalCenter: parent.verticalCenter
                    }
                  }

                  MouseArea {
                    id: pickMa
                    anchors.fill: parent
                    hoverEnabled: true
                    cursorShape: Qt.PointingHandCursor
                    onClicked: root.togglePinPickerBoard(modelData)
                  }
                }
              }
            }
          }

          Rectangle {
            width: pinPickerCol.width
            height: 1
            color: Util.alpha(root.foreground, 0.10)
          }

          Rectangle {
            width: pinPickerCol.width
            height: 28
            radius: root.controlRadius
            color: newPickBoardMa.containsMouse ? Style.hoverFillFor(root.foreground, root.accent) : "transparent"

            Row {
              anchors.fill: parent
              anchors.leftMargin: 8
              anchors.rightMargin: 8
              spacing: 8

              OpticalGlyph {
                width: 14
                height: 14
                text: "󰐕"
                fontFamily: root.fontFamily
                fontSize: Style.font.iconSmall
                color: root.metaColor
                anchors.verticalCenter: parent.verticalCenter
              }

              Text {
                text: "New board..."
                textFormat: Text.PlainText
                color: root.foreground
                font.family: root.fontFamily
                font.pixelSize: Style.font.body
                anchors.verticalCenter: parent.verticalCenter
              }
            }

            MouseArea {
              id: newPickBoardMa
              anchors.fill: parent
              hoverEnabled: true
              cursorShape: Qt.PointingHandCursor
              onClicked: root.beginCreateBoard()
            }
          }
        }
      }

      // Shortcuts panel — inside the bar; above the bar is clipped by barClipper.
      BorderSurface {
        id: shortcutsPopup
        visible: root.shortcutsOpen
        anchors.top: parent.top
        anchors.topMargin: bar.contentTopInset + headerRow.height + 8
        anchors.right: parent.right
        anchors.rightMargin: bar.contentRightInset
        width: 260
        height: shortcutsCol.implicitHeight + contentTopInset + contentBottomInset
        color: root.popupBackground
        borderSpec: root.popupBorderSpec
        radius: root.cardRadius
        padding: 10
        z: 30

        Column {
          id: shortcutsCol
          anchors.left: parent.left
          anchors.right: parent.right
          anchors.top: parent.top
          anchors.topMargin: shortcutsPopup.contentTopInset
          anchors.rightMargin: shortcutsPopup.contentRightInset
          anchors.leftMargin: shortcutsPopup.contentLeftInset
          spacing: 1

          Text {
            text: "Shortcuts"
            color: root.foreground
            font.family: root.fontFamily
            font.pixelSize: Style.font.title
          }
          Repeater {
            model: [
              { key: "← →", action: "Select" },
              { key: "Shift+← →", action: "Range (or click)" },
              { key: "↓", action: "Mark (or Ctrl+Click)" },
              { key: "Space", action: "Quick Look" },
              { key: "Enter", action: "Paste" },
              { key: "Ctrl+P", action: "Pin / unpin" },
              { key: "Tab", action: "Switch board" },
              { key: "Ctrl+N", action: "New board" },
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
        if (root.creatingBoard || root.renamingBoard !== "") {
          if (event.key === Qt.Key_Escape) {
            root.cancelBoardEdits()
            root.restoreBarKeyFocus()
            event.accepted = true
          }
          return
        }
        if (root.pinPickerOpen && event.key === Qt.Key_Escape) {
          root.closePinPicker()
          event.accepted = true
          return
        }
        if (root.searchOpen)
          return

        var ctrl = !!(event.modifiers & Qt.ControlModifier)
        var shift = !!(event.modifiers & Qt.ShiftModifier)

        if (event.key === Qt.Key_Escape) {
          if (root.previewOpen)
            root.previewOpen = false
          else if (root.pinPickerOpen)
            root.closePinPicker()
          else if (root.shortcutsOpen)
            root.shortcutsOpen = false
          else if (root.picks.length)
            root.clearMarks()
          else
            root.dismiss()
          event.accepted = true
        } else if (event.key === Qt.Key_Space && !ctrl) {
          root.togglePreview()
          event.accepted = true
        } else if (root.previewOpen && event.key === Qt.Key_Up) {
          root.scrollPreviewBy(-60)
          event.accepted = true
        } else if (root.previewOpen && event.key === Qt.Key_Down) {
          root.scrollPreviewBy(60)
          event.accepted = true
        } else if (root.previewOpen && event.key === Qt.Key_PageUp) {
          root.scrollPreviewBy(-240)
          event.accepted = true
        } else if (root.previewOpen && event.key === Qt.Key_PageDown) {
          root.scrollPreviewBy(240)
          event.accepted = true
        } else if (event.key === Qt.Key_Tab) {
          root.cycleBoard(1)
          event.accepted = true
        } else if (event.key === Qt.Key_Backtab) {
          root.cycleBoard(-1)
          event.accepted = true
        } else if (ctrl && event.key === Qt.Key_Left) {
          root.cycleBoard(-1)
          event.accepted = true
        } else if (ctrl && event.key === Qt.Key_Right) {
          root.cycleBoard(1)
          event.accepted = true
        } else if (event.key === Qt.Key_Left) {
          root.select(-1, shift)
          event.accepted = true
        } else if (event.key === Qt.Key_Right) {
          root.select(1, shift)
          event.accepted = true
        } else if (event.key === Qt.Key_Home) {
          root.selectAbsolute(0, shift)
          event.accepted = true
        } else if (event.key === Qt.Key_End) {
          root.selectAbsolute(displayModel.count - 1, shift)
          event.accepted = true
        } else if (event.key === Qt.Key_Down) {
          if (!event.isAutoRepeat)
            root.toggleMark()
          event.accepted = true
        } else if (event.key === Qt.Key_Return || event.key === Qt.Key_Enter) {
          root.pasteSelected()
          event.accepted = true
        } else if (ctrl && event.key === Qt.Key_P) {
          if (shift)
            root.togglePinForDisplayIndex(root.selectedIndex, true)
          else
            root.quickPinSelected()
          event.accepted = true
        } else if (ctrl && event.key === Qt.Key_N) {
          root.beginCreateBoard()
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
        } else if (event.key === Qt.Key_Delete) {
          root.removeSelected()
          event.accepted = true
        } else if (!ctrl && event.text && event.text.length === 1 && event.text.charCodeAt(0) > 32 && event.text.charCodeAt(0) !== 127) {
          root.openSearch(event.text)
          event.accepted = true
        }
      }
      }
    }
  }
}
}
