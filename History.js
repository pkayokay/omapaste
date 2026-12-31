.pragma library

// Keep presets matching src/store.rs KEEP_PRESETS.
var KEEP_PRESETS = [
  { key: "1h", label: "1h", seconds: 3600 },
  { key: "1d", label: "1d", seconds: 86400 },
  { key: "7d", label: "7d", seconds: 604800 },
  { key: "forever", label: "∞", seconds: null }
]

var DEFAULT_KEEP = "1d"
var DEFAULT_MAX_ITEMS = 300
var DEFAULT_PINBOARD = "Pinned"

function shouldSeedDemo(envValue) {
  return String(envValue || "").trim() === "1"
}

function sliceCodePoints(str, max) {
  var s = String(str || "")
  var out = ""
  var count = 0
  for (var i = 0; i < s.length && count < max; i++) {
    var code = s.charCodeAt(i)
    if (code >= 0xD800 && code <= 0xDBFF && i + 1 < s.length) {
      var next = s.charCodeAt(i + 1)
      if (next >= 0xDC00 && next <= 0xDFFF) {
        out += s.charAt(i) + s.charAt(i + 1)
        i++
        count++
        continue
      }
    }
    if (code >= 0xD800 && code <= 0xDFFF)
      continue
    out += s.charAt(i)
    count++
  }
  return out
}

function normalizeBoardName(name) {
  var s = sliceCodePoints(String(name || "").replace(/\s+/g, " ").trim(), 24).trim()
  if (!s.length)
    return ""
  var lower = s.toLowerCase()
  if (lower === "clipboard" || lower === "history" || lower === "all")
    return ""
  return s
}

function keepByKey(key) {
  var k = String(key || "")
  for (var i = 0; i < KEEP_PRESETS.length; i++) {
    if (KEEP_PRESETS[i].key === k)
      return KEEP_PRESETS[i]
  }
  return null
}

function nextKeep(current) {
  var index = 1
  for (var i = 0; i < KEEP_PRESETS.length; i++) {
    if (KEEP_PRESETS[i].key === String(current || "")) {
      index = i
      break
    }
  }
  return KEEP_PRESETS[(index + 1) % KEEP_PRESETS.length]
}

function keepUntilFrom(preset, nowSecs) {
  var spec = keepByKey(preset) || keepByKey(DEFAULT_KEEP)
  if (!spec || spec.seconds === null || spec.seconds === undefined)
    return null
  return Number(nowSecs) + Number(spec.seconds)
}

function applyDefaultKeep(entry, defaultKeep, nowSecs) {
  // Apply before normalize defaults keep to 1d, so config default_keep wins
  // when the incoming payload omitted keep.
  if (!entry || typeof entry !== "object")
    return null
  var incoming = {}
  for (var k in entry) {
    if (Object.prototype.hasOwnProperty.call(entry, k))
      incoming[k] = entry[k]
  }
  var hadKeep = incoming.keep !== undefined && incoming.keep !== null && String(incoming.keep).length > 0
  if (!hadKeep)
    incoming.keep = keepByKey(defaultKeep) ? String(defaultKeep) : DEFAULT_KEEP
  else if (!keepByKey(incoming.keep))
    incoming.keep = keepByKey(defaultKeep) ? String(defaultKeep) : DEFAULT_KEEP

  var e = normalizeEntry(incoming)
  if (!e)
    return null
  if (e.keep_until === undefined) {
    var until = keepUntilFrom(e.keep, nowSecs || (Date.now() / 1000))
    e.keep_until = until === null ? null : until
  }
  return e
}

function isExpired(entry, nowSecs) {
  var e = normalizeEntry(entry)
  if (!e)
    return true
  if (e.board)
    return false
  if (e.keep_until === null || e.keep_until === undefined)
    return false
  var until = Number(e.keep_until)
  if (isNaN(until))
    return false
  return Number(nowSecs) >= until
}

function decodedPathFromLine(line) {
  var s = String(line || "").trim()
  if (s.indexOf("file://") !== 0)
    return s
  var rest = s.substring(7)
  try {
    return decodeURIComponent(rest)
  } catch (e) {
    return rest
  }
}

function lineIsOmapasteImageRef(line) {
  var s = String(line || "").trim()
  if (!s)
    return false
  var decoded = decodedPathFromLine(s)
  if (decoded.indexOf("omapaste/qml-images/") >= 0 || decoded.indexOf("/omapaste/qml-images/") >= 0)
    return true
  if (s.indexOf("omapaste%2Fqml-images") >= 0 || s.indexOf("omapaste%2fqml-images") >= 0)
    return true
  if (/^[a-f0-9]{64}\.(png|jpe?g|webp|gif|bmp|tiff)$/i.test(s))
    return true
  if (/^[a-f0-9]{64}\.(png|jpe?g|webp|gif|bmp|tiff)$/i.test(decoded))
    return true
  if (s.indexOf("file://") === 0)
    return false
  if (s.indexOf("://") >= 0)
    return false
  return s.indexOf("/omapaste/qml-images/") >= 0
}

function isOmapasteImageRef(text) {
  var raw = String(text || "")
  if (!raw.trim())
    return false
  var lines = raw.split(/\r?\n/)
  var refs = []
  for (var i = 0; i < lines.length; i++) {
    var line = String(lines[i] || "").trim()
    if (!line)
      continue
    if (line.toLowerCase() === "copy")
      continue
    refs.push(line)
  }
  if (!refs.length)
    return false
  for (var j = 0; j < refs.length; j++) {
    if (!lineIsOmapasteImageRef(refs[j]))
      return false
  }
  return true
}

function pruneOmapasteImageRefClips(history) {
  var values = Array.isArray(history) ? history : []
  var out = []
  for (var i = 0; i < values.length; i++) {
    var entry = normalizeEntry(values[i])
    if (!entry)
      continue
    if (entry.type === "text" && isOmapasteImageRef(entry.text))
      continue
    out.push(entry)
  }
  return out
}

function normalizeEntry(value) {
  if (!value || typeof value !== "object")
    return null

  var board = normalizeBoardName(value.board)
  var type = String(value.type || "")
  if (type === "text") {
    var text = String(value.text || "")
    if (!text.trim().length)
      return null
    if (isOmapasteImageRef(text))
      return null
    var te = {
      type: "text",
      text: text,
      hash: String(value.hash || ""),
      ts: Number(value.ts || 0),
      kind: String(value.kind || "Text"),
      keep: board ? "forever" : String(value.keep || DEFAULT_KEEP),
      chars: text.length,
      board: board
    }
    if (board || value.keep_until === null)
      te.keep_until = null
    else if (value.keep_until !== undefined)
      te.keep_until = Number(value.keep_until)
    else
      te.keep_until = keepUntilFrom(te.keep, te.ts || (Date.now() / 1000))
    return te
  }

  if (type === "image") {
    var path = String(value.path || "")
    if (!path)
      return null
    var ie = {
      type: "image",
      path: path,
      mime: String(value.mime || "image/png"),
      hash: String(value.hash || ""),
      ts: Number(value.ts || 0),
      kind: String(value.kind || "Image"),
      keep: board ? "forever" : String(value.keep || DEFAULT_KEEP),
      chars: 0,
      board: board
    }
    if (board || value.keep_until === null)
      ie.keep_until = null
    else if (value.keep_until !== undefined)
      ie.keep_until = Number(value.keep_until)
    else
      ie.keep_until = keepUntilFrom(ie.keep, ie.ts || (Date.now() / 1000))
    return ie
  }

  return null
}

// Only allow deletes/copies under the plugin image dir (no path traversal).
function isManagedImagePath(path, imageDir) {
  var p = String(path || "")
  var dir = String(imageDir || "")
  if (!p || !dir)
    return false
  if (dir.charAt(dir.length - 1) === "/")
    dir = dir.substring(0, dir.length - 1)
  if (p.indexOf(dir + "/") !== 0)
    return false
  var rest = p.substring(dir.length + 1)
  if (!rest.length || rest.indexOf("..") >= 0)
    return false
  return true
}

function managedImagePathsOnly(paths, imageDir) {
  var list = Array.isArray(paths) ? paths : []
  var out = []
  for (var i = 0; i < list.length; i++) {
    if (isManagedImagePath(list[i], imageDir))
      out.push(String(list[i]))
  }
  return out
}

function baseEntryKey(entry) {
  if (!entry)
    return ""
  if (entry.hash)
    return String(entry.hash)
  if (entry.type === "image")
    return "image:" + String(entry.path || "")
  return "text:" + String(entry.text || "")
}

function entryKey(entry) {
  if (!entry)
    return ""
  return JSON.stringify([normalizeBoardName(entry.board), baseEntryKey(entry)])
}

// Cap only regular clipboard history to maxItems; pinned clips are never evicted.
function capHistory(history, limit) {
  var max = limit === undefined || limit === null ? DEFAULT_MAX_ITEMS : Number(limit)
  if (isNaN(max) || max < 1)
    max = DEFAULT_MAX_ITEMS
  var values = Array.isArray(history) ? history : []
  var out = []
  var unpinnedCount = 0
  for (var i = 0; i < values.length; i++) {
    var entry = normalizeEntry(values[i])
    if (!entry)
      continue
    if (entry.board) {
      out.push(entry)
    } else if (unpinnedCount < max) {
      unpinnedCount++
      out.push(entry)
    }
  }
  return out
}

function normalizePinboards(boards, history) {
  var seen = Object.create(null)
  var out = []
  var source = Array.isArray(boards) ? boards : [DEFAULT_PINBOARD]
  for (var i = 0; i < source.length; i++) {
    var name = normalizeBoardName(source[i])
    if (name && !seen[name]) {
      seen[name] = true
      out.push(name)
    }
  }
  var values = Array.isArray(history) ? history : []
  for (var j = 0; j < values.length; j++) {
    var entry = values[j]
    var b = entry ? normalizeBoardName(entry.board) : ""
    if (b && !seen[b]) {
      seen[b] = true
      out.push(b)
    }
  }
  return out
}

function parsePinboards(raw, history) {
  if (raw === undefined || raw === null || !String(raw).trim().length)
    return normalizePinboards([DEFAULT_PINBOARD], history)
  try {
    var parsed = JSON.parse(String(raw))
    if (Array.isArray(parsed))
      return normalizePinboards(parsed, history)
  } catch (e) {}
  return normalizePinboards([DEFAULT_PINBOARD], history)
}

function boardsForEntry(history, entry) {
  var target = baseEntryKey(entry)
  if (!target)
    return []
  var values = Array.isArray(history) ? history : []
  var seen = Object.create(null)
  var out = []
  for (var i = 0; i < values.length; i++) {
    var item = normalizeEntry(values[i])
    if (!item || !item.board)
      continue
    if (baseEntryKey(item) === target && !seen[item.board]) {
      seen[item.board] = true
      out.push(item.board)
    }
  }
  return out
}

function isPinnedTo(history, entry, boardName) {
  var board = normalizeBoardName(boardName)
  if (!board)
    return false
  return boardsForEntry(history, entry).indexOf(board) >= 0
}

function pinEntryObjectToBoard(history, entry, boardName, nowSecs) {
  var board = normalizeBoardName(boardName)
  var values = Array.isArray(history) ? history.slice() : []
  var src = normalizeEntry(entry)
  if (!board || !src)
    return values
  var copy = {}
  for (var k in src) {
    if (Object.prototype.hasOwnProperty.call(src, k))
      copy[k] = src[k]
  }
  copy.board = board
  copy.keep = "forever"
  copy.keep_until = null
  copy.ts = Number(nowSecs || (Date.now() / 1000))
  var pinned = normalizeEntry(copy)
  if (!pinned)
    return values
  var key = entryKey(pinned)
  var out = [pinned]
  for (var i = 0; i < values.length; i++) {
    var existing = normalizeEntry(values[i])
    if (!existing || entryKey(existing) === key)
      continue
    out.push(existing)
  }
  return out
}

function pinEntryToBoard(history, index, boardName, nowSecs) {
  var values = Array.isArray(history) ? history : []
  var target = Number(index)
  if (isNaN(target) || target < 0 || target >= values.length)
    return values.slice()
  return pinEntryObjectToBoard(values, values[target], boardName, nowSecs)
}

function unpinEntryFromBoard(history, entry, boardName) {
  var board = normalizeBoardName(boardName)
  var target = baseEntryKey(entry)
  var values = Array.isArray(history) ? history : []
  if (!board || !target)
    return values.slice()
  var out = []
  for (var i = 0; i < values.length; i++) {
    var item = normalizeEntry(values[i])
    if (!item)
      continue
    if (item.board === board && baseEntryKey(item) === target)
      continue
    out.push(item)
  }
  return out
}

function togglePinEntry(history, index, boardName, nowSecs) {
  var values = Array.isArray(history) ? history : []
  var target = Number(index)
  if (isNaN(target) || target < 0 || target >= values.length)
    return values.slice()
  var entry = normalizeEntry(values[target])
  if (!entry)
    return values.slice()
  if (entry.board)
    return removeEntryAt(values, target)
  var board = normalizeBoardName(boardName) || DEFAULT_PINBOARD
  if (isPinnedTo(values, entry, board))
    return unpinEntryFromBoard(values, entry, board)
  return pinEntryToBoard(values, target, board, nowSecs)
}

function renameBoardInHistory(history, oldName, newName) {
  var from = normalizeBoardName(oldName)
  var to = normalizeBoardName(newName)
  var values = Array.isArray(history) ? history : []
  if (!from || !to || from === to)
    return values.slice()
  var seen = Object.create(null)
  var out = []
  for (var i = 0; i < values.length; i++) {
    var item = normalizeEntry(values[i])
    if (!item)
      continue
    if (item.board === from)
      item.board = to
    var k = entryKey(item)
    if (seen[k])
      continue
    seen[k] = true
    out.push(item)
  }
  return out
}

function removeBoardFromHistory(history, boardName) {
  var board = normalizeBoardName(boardName)
  var values = Array.isArray(history) ? history : []
  if (!board)
    return values.slice()
  var out = []
  for (var i = 0; i < values.length; i++) {
    var item = normalizeEntry(values[i])
    if (!item || item.board === board)
      continue
    out.push(item)
  }
  return out
}

function countForBoard(history, boardName, nowSecs) {
  var targetBoard = normalizeBoardName(boardName)
  var values = Array.isArray(history) ? history : []
  var now = Number(nowSecs || (Date.now() / 1000))
  var count = 0
  for (var i = 0; i < values.length; i++) {
    var entry = normalizeEntry(values[i])
    if (!entry || isExpired(entry, now))
      continue
    if (entry.board === targetBoard)
      count++
  }
  return count
}

function parseHistory(raw) {
  try {
    var parsed = JSON.parse(String(raw || "[]"))
    var next = []
    if (!Array.isArray(parsed))
      return next
    for (var i = 0; i < parsed.length; i++) {
      var entry = normalizeEntry(parsed[i])
      if (entry)
        next.push(entry)
    }
    return next
  } catch (e) {
    return []
  }
}

function addEntry(history, entry, limit, defaultKeep) {
  var now = Date.now() / 1000
  var normalized = applyDefaultKeep(entry, defaultKeep || DEFAULT_KEEP, now)
  var max = limit === undefined || limit === null ? DEFAULT_MAX_ITEMS : Number(limit)
  if (isNaN(max) || max < 1)
    max = DEFAULT_MAX_ITEMS
  if (!normalized)
    return capHistory(Array.isArray(history) ? visibleHistory(history, now) : [], max)

  var key = entryKey(normalized)
  var next = [normalized]
  var values = Array.isArray(history) ? history : []
  for (var i = 0; i < values.length; i++) {
    var existing = normalizeEntry(values[i])
    if (!existing || entryKey(existing) === key)
      continue
    if (isExpired(existing, now))
      continue
    next.push(existing)
  }
  return capHistory(next, max)
}

function removeEntryAt(history, index) {
  var values = Array.isArray(history) ? history.slice() : []
  var target = Number(index)
  if (isNaN(target) || target < 0 || target >= values.length)
    return values
  values.splice(target, 1)
  return values
}

// Image paths present in oldHistory but not in newHistory (expiry, delete, cap).
function imagePathsRemoved(oldHistory, newHistory) {
  var kept = {}
  var newList = Array.isArray(newHistory) ? newHistory : []
  for (var i = 0; i < newList.length; i++) {
    var entry = normalizeEntry(newList[i])
    if (entry && entry.type === "image" && entry.path)
      kept[String(entry.path)] = true
  }
  var out = []
  var oldList = Array.isArray(oldHistory) ? oldHistory : []
  for (var j = 0; j < oldList.length; j++) {
    var old = normalizeEntry(oldList[j])
    if (old && old.type === "image" && old.path && !kept[String(old.path)])
      out.push(String(old.path))
  }
  return out
}

function touchEntryAt(history, index, nowSecs) {
  var values = Array.isArray(history) ? history.slice() : []
  var target = Number(index)
  if (isNaN(target) || target < 0 || target >= values.length)
    return values
  var entry = normalizeEntry(values[target])
  if (!entry)
    return values
  entry.ts = Number(nowSecs || (Date.now() / 1000))
  values.splice(target, 1)
  values.unshift(entry)
  return values
}

function updateEntryAt(history, index, mutator) {
  var values = Array.isArray(history) ? history.slice() : []
  var target = Number(index)
  if (isNaN(target) || target < 0 || target >= values.length)
    return values
  var entry = normalizeEntry(values[target])
  if (!entry)
    return values
  var updated = mutator(entry)
  if (!updated)
    return values
  values[target] = normalizeEntry(updated) || entry
  return values
}

function cycleKeepAt(history, index, nowSecs) {
  return updateEntryAt(history, index, function (entry) {
    var nxt = nextKeep(entry.keep)
    entry.keep = nxt.key
    entry.keep_until = keepUntilFrom(nxt.key, nowSecs || (Date.now() / 1000))
    return entry
  })
}

function renameKindAt(history, index, kind) {
  return updateEntryAt(history, index, function (entry) {
    var label = String(kind || "").trim()
    if (!label.length)
      return entry
    entry.kind = label.slice(0, 32)
    return entry
  })
}

function parseEntryJson(line) {
  var raw = String(line || "").trim()
  if (!raw)
    return null
  try {
    return normalizeEntry(JSON.parse(raw))
  } catch (e) {
    return null
  }
}

function previewText(entry) {
  if (!entry)
    return ""
  if (entry.type === "image")
    return "Image"
  return String(entry.text || "").replace(/\s+/g, " ")
}

function keepLabel(keep) {
  var spec = keepByKey(keep)
  return spec ? spec.label : String(keep || "")
}

function charLabel(entry) {
  if (!entry || entry.type === "image")
    return ""
  var n = entry.chars !== undefined ? Number(entry.chars) : String(entry.text || "").length
  if (isNaN(n))
    n = 0
  return n === 1 ? "1 character" : n + " characters"
}

function matchesFilter(entry, filter) {
  var needle = String(filter || "").trim().toLowerCase()
  if (!needle)
    return true
  if (entry.type === "image")
    return "image".indexOf(needle) >= 0 || String(entry.kind || "").toLowerCase().indexOf(needle) >= 0
  return String(entry.text || "").toLowerCase().indexOf(needle) >= 0
    || String(entry.kind || "").toLowerCase().indexOf(needle) >= 0
}

function visibleHistory(history, nowSecs) {
  var values = Array.isArray(history) ? history : []
  var now = Number(nowSecs || (Date.now() / 1000))
  var out = []
  for (var i = 0; i < values.length; i++) {
    var entry = normalizeEntry(values[i])
    if (!entry || isExpired(entry, now))
      continue
    out.push(entry)
  }
  return out
}

function displayRows(history, filter, limit, nowSecs, boardName) {
  var now = Number(nowSecs || (Date.now() / 1000))
  var targetBoard = normalizeBoardName(boardName)
  var values = Array.isArray(history) ? history : []
  var max = limit === undefined || limit === null ? 40 : Number(limit)
  if (isNaN(max) || max < 1)
    max = 40
  var pinnedByBase = Object.create(null)
  for (var p = 0; p < values.length; p++) {
    var pe = normalizeEntry(values[p])
    if (pe && pe.board)
      pinnedByBase[baseEntryKey(pe)] = true
  }
  var rows = []
  for (var i = 0; i < values.length && rows.length < max; i++) {
    var entry = normalizeEntry(values[i])
    if (!entry || entry.board !== targetBoard || isExpired(entry, now) || !matchesFilter(entry, filter))
      continue
    rows.push({
      clipKey: entryKey(entry),
      entryType: entry.type,
      fullText: entry.type === "text" ? entry.text : "",
      previewText: previewText(entry),
      path: entry.type === "image" ? entry.path : "",
      mime: entry.mime || "",
      hash: entry.hash || "",
      kind: entry.kind || (entry.type === "image" ? "Image" : "Text"),
      keep: entry.keep || DEFAULT_KEEP,
      keepLabel: keepLabel(entry.keep || DEFAULT_KEEP),
      chars: entry.type === "text" ? (entry.chars || String(entry.text || "").length) : 0,
      charLabel: charLabel(entry),
      ts: entry.ts || 0,
      board: entry.board || "",
      pinned: !!entry.board || !!pinnedByBase[baseEntryKey(entry)],
      historyIndex: i
    })
  }
  return rows
}

// Multi-select: clip keys in the order they were marked, which is paste order.
function togglePick(picks, key) {
  return picks.indexOf(key) >= 0
    ? picks.filter(function (k) { return k !== key })
    : picks.concat([key])
}

// Cards run newest first, so a range is reversed to paste in the order it was copied.
// base is what was already marked before the range started.
function rangePick(keys, from, to, base) {
  var range = keys.slice(Math.min(from, to), Math.max(from, to) + 1).reverse()
  if (range.length < 2)
    return base
  return base.filter(function (k) { return range.indexOf(k) < 0 }).concat(range)
}

// The clipboard holds one thing at a time, so neighbouring text clips merge into
// a single paste and each image is its own.
function pasteParts(rows) {
  var parts = []
  for (var i = 0; i < rows.length; i++) {
    var row = rows[i]
    var last = parts[parts.length - 1]
    if (row.entryType === "image")
      parts.push({ type: "image", path: row.path, mime: row.mime || "image/png", hash: row.hash || "" })
    else if (last && last.type === "text")
      last.text += "\n" + row.fullText
    else
      parts.push({ type: "text", text: row.fullText })
  }
  return parts
}

function ageLabel(ts, nowSecs) {
  var t = Number(ts || 0)
  var now = Number(nowSecs || 0)
  if (!t || !now || now < t)
    return ""
  var delta = Math.max(0, Math.floor(now - t))
  if (delta < 12)
    return "just now"
  if (delta < 60)
    return delta === 1 ? "1 second ago" : delta + " seconds ago"
  if (delta < 3600) {
    var minutes = Math.floor(delta / 60)
    return minutes === 1 ? "1 minute ago" : minutes + " minutes ago"
  }
  if (delta < 86400) {
    var hours = Math.floor(delta / 3600)
    return hours === 1 ? "1 hour ago" : hours + " hours ago"
  }
  var days = Math.floor(delta / 86400)
  return days === 1 ? "1 day ago" : days + " days ago"
}

// GTK parity: src/ui.rs should_reopen_after_drag, card drag prepare gate, clip MIME.
function shouldReopenAfterDrag(cancelled, panelHidden) {
  return cancelled && panelHidden
}

function cardDragPrepareAllowed(kindEditing, blockCardDrag, dragPanelHidden) {
  return !kindEditing && !blockCardDrag && !dragPanelHidden
}

// Card pointer state machine (Overlay MouseArea). Headless stand-in for
// click-vs-drag after search/rename TextInput focus.
function cardPointerPressState() {
  return { dragStarted: false, suppressClick: false }
}

function cardPointerMoveDecision(dx, dy, thresholdPx, prepareAllowed, dragStarted) {
  if (dragStarted || !prepareAllowed)
    return { startDrag: false, suppressClick: false }
  var dist = Math.abs(Number(dx) || 0) + Math.abs(Number(dy) || 0)
  if (dist < Number(thresholdPx) || isNaN(dist))
    return { startDrag: false, suppressClick: false }
  return { startDrag: true, suppressClick: true }
}

function shouldSelectOnCardClick(suppressClick) {
  return !suppressClick
}

function shouldRestoreBarKeyFocusAfterCardSelect(kindEditing) {
  return !kindEditing
}

function shouldBlockCardDragAfterKindCommit(wasEditing) {
  return !!wasEditing
}

function dragMimeData(entryType, fullText, path, fileUrlFn) {
  if (entryType === "image") {
    var url = fileUrlFn(path)
    return {
      "text/uri-list": url + "\r\n",
      "image/png": url
    }
  }
  return {
    "text/plain": fullText,
    "text/plain;charset=utf-8": fullText
  }
}
