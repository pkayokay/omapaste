#!/usr/bin/env node
// Headless parity checks for History.js + Config.js (QML .pragma library).
// Run: node tests/qml-parity.mjs

import fs from "node:fs"
import path from "node:path"
import { fileURLToPath } from "node:url"
import vm from "node:vm"

const root = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..")
let failed = 0

function assert( cond, msg ) {
  if ( !cond ) {
    failed++
    console.error( "FAIL:", msg )
  } else {
    console.log( "ok:", msg )
  }
}

function loadLibrary( file ) {
  const src = fs.readFileSync( path.join( root, file ), "utf8" )
    .replace( /^\.pragma library\s*/m, "" )
  const sandbox = { console }
  vm.createContext( sandbox )
  vm.runInContext( src + "\nthis.__exports = {" +
    "KEEP_PRESETS,DEFAULT_KEEP,DEFAULT_MAX_ITEMS,DEFAULT_PINBOARD,shouldSeedDemo,normalizeBoardName," +
    "keepByKey,nextKeep,keepUntilFrom,applyDefaultKeep,isExpired," +
    "normalizeEntry,baseEntryKey,entryKey,capHistory,normalizePinboards,parsePinboards," +
    "boardsForEntry,isPinnedTo,pinEntryObjectToBoard,pinEntryToBoard,unpinEntryFromBoard,togglePinEntry," +
    "renameBoardInHistory,removeBoardFromHistory,countForBoard," +
    "parseHistory,addEntry,removeEntryAt,imagePathsRemoved,touchEntryAt," +
    "cycleKeepAt,renameKindAt,parseEntryJson,previewText,keepLabel," +
    "charLabel,matchesFilter,visibleHistory,displayRows,ageLabel," +
    "shouldReopenAfterDrag,cardDragPrepareAllowed,dragMimeData,isOmapasteImageRef,pruneOmapasteImageRefClips," +
    "cardPointerPressState,cardPointerMoveDecision,shouldSelectOnCardClick," +
    "shouldRestoreBarKeyFocusAfterCardSelect,shouldBlockCardDragAfterKindCommit," +
    "isManagedImagePath,managedImagePathsOnly,togglePick,rangePick,pasteParts" +
    "};", sandbox )
  return sandbox.__exports
}

function loadConfig( file ) {
  const src = fs.readFileSync( path.join( root, file ), "utf8" )
    .replace( /^\.pragma library\s*/m, "" )
  const sandbox = { console }
  vm.createContext( sandbox )
  vm.runInContext( src + "\nthis.__exports = { DEFAULTS, normalize, parse };", sandbox )
  return sandbox.__exports
}

const H = loadLibrary( "History.js" )
const C = loadConfig( "Config.js" )

// --- Config ---
assert( C.normalize( null ).default_keep === "1d", "config default_keep" )
assert( C.normalize( null ).max_bytes === 8000000, "config max_bytes default" )
assert( C.normalize( { max_bytes: 1024 } ).max_bytes === 1024, "config max_bytes override" )
assert( C.normalize( { default_keep: "7d", max_items: 50, paste_keys: "ctrl-v" } ).paste_keys === "ctrl-v", "config paste_keys" )
assert( C.normalize( { default_keep: "nope" } ).default_keep === "1d", "config rejects bad keep" )
assert( C.parse( "{ bad" ).max_items === 300, "config parse fallback" )

// --- Keep cycle ---
assert( H.nextKeep( "1h" ).key === "1d", "keep 1h→1d" )
assert( H.nextKeep( "1d" ).key === "7d", "keep 1d→7d" )
assert( H.nextKeep( "7d" ).key === "forever", "keep 7d→forever" )
assert( H.nextKeep( "forever" ).key === "1h", "keep forever→1h" )
assert( H.keepUntilFrom( "forever", 1000 ) === null, "forever keep_until null" )
assert( H.keepUntilFrom( "1h", 1000 ) === 4600, "1h keep_until" )

// --- Normalize / add / default_keep from config ---
// Use "now" near Date.now so addEntry's internal clock doesn't treat clips as expired.
const now = Math.floor( Date.now() / 1000 )
let hist = []
hist = H.addEntry( hist, { type: "text", text: "alpha", hash: "h1", ts: now }, 10, "7d" )
assert( hist.length === 1, "add first clip" )
assert( hist[0].keep === "7d", "new clip uses config default_keep=7d" )
assert( typeof hist[0].keep_until === "number" && hist[0].keep_until > now, "7d keep_until in future" )

assert( hist[0].chars === 5, "char count" )
assert( H.charLabel( hist[0] ) === "5 characters", "charLabel" )

hist = H.addEntry( hist, { type: "text", text: "alpha", hash: "h1", ts: now }, 10, "7d" )
assert( hist.length === 1, "dedupe by hash" )

hist = H.addEntry( hist, { type: "text", text: "beta", hash: "h2", ts: now }, 10, "1d" )
assert( hist[0].text === "beta", "newest first" )
assert( hist.length === 2, "two clips" )
assert( hist[1].keep === "7d", "older clip keeps prior default_keep" )

// Explicit keep on payload wins over config default
hist = H.addEntry( hist, { type: "text", text: "gamma", hash: "h3", ts: now, keep: "1h" }, 10, "7d" )
assert( hist[0].keep === "1h", "explicit keep wins over config default" )

// --- Expiry ---
const expired = H.normalizeEntry( {
  type: "text", text: "old", hash: "hexp", ts: now - 100,
  keep: "1h", keep_until: now - 1
} )
assert( H.isExpired( expired, now ), "expired clip detected" )
assert( H.visibleHistory( [ expired, hist[0] ], now ).length === 1, "visibleHistory hides expired" )
assert( H.displayRows( [ expired, ...hist ], "", 40, now ).length === hist.length, "displayRows skips expired" )

// --- Cycle keep ---
hist = H.cycleKeepAt( [ { type: "text", text: "c", hash: "hc", ts: now, keep: "1d" } ], 0, now )
assert( hist[0].keep === "7d", "cycle 1d→7d exact" )

// --- Rename ---
hist = H.renameKindAt( hist, 0, "  Code  " )
assert( hist[0].kind === "Code", "rename trims" )
hist = H.renameKindAt( hist, 0, "x".repeat( 40 ) )
assert( hist[0].kind.length === 32, "rename caps at 32" )

// --- Filter / search ---
assert( H.matchesFilter( hist[0], "x" ), "filter kind" )
assert( !H.matchesFilter( { type: "text", text: "zzz", kind: "Text" }, "nope" ), "filter miss" )
const withBeta = [
  { type: "text", text: "beta hello", hash: "hb", ts: now, keep: "1d" },
  { type: "text", text: "other", hash: "ho", ts: now, keep: "1d" }
]
assert( H.displayRows( withBeta, "beta", 40, now ).length === 1, "displayRows filter" )

// --- Remove ---
const n = withBeta.length
const afterRm = H.removeEntryAt( withBeta, 0 )
assert( afterRm.length === n - 1, "removeEntryAt" )

const imgPath = "/tmp/omapaste-test.png"
const imgEntry = H.normalizeEntry( { type: "image", path: imgPath, mime: "image/png", hash: "imgp", ts: now } )
assert( H.imagePathsRemoved( [ imgEntry ], [] ).indexOf( imgPath ) >= 0, "imagePathsRemoved drop" )
assert( H.imagePathsRemoved( [ imgEntry ], [ imgEntry ] ).length === 0, "imagePathsRemoved keep" )

let touchHist = []
touchHist = H.addEntry( touchHist, { type: "text", text: "a", hash: "ht1", ts: now }, 10, "1d" )
touchHist = H.addEntry( touchHist, { type: "text", text: "b", hash: "ht2", ts: now }, 10, "1d" )
touchHist = H.touchEntryAt( touchHist, 1, now + 5 )
assert( touchHist.length === 2, "touch keeps count" )
assert( touchHist[0].text === "a", "touch moves to front" )
assert( touchHist[0].ts === now + 5, "touch updates ts" )

// --- Image ---
const img = H.normalizeEntry( { type: "image", path: "/tmp/x.png", mime: "image/png", hash: "img1", ts: now } )
assert( img && img.kind === "Image" && img.chars === 0, "image normalize" )
assert( H.previewText( img ) === "Image", "image preview" )

// --- Age ---
assert( H.ageLabel( now - 30, now ) === "30 seconds ago", "age seconds" )
assert( H.ageLabel( now - 120, now ) === "2 minutes ago", "age minutes" )
assert( H.ageLabel( now - 7200, now ) === "2 hours ago", "age hours" )
assert( H.ageLabel( now - 90000, now ) === "1 day ago", "age days" )
assert( H.ageLabel( now - 11, now ) === "just now", "age just now" )
assert( H.ageLabel( now - 1, now ) === "just now", "age one second just now" )
assert( H.ageLabel( now - 60, now ) === "1 minute ago", "age one minute" )

// --- Drag (GTK parity helpers; Wayland drag UI is manual) ---
assert( H.shouldReopenAfterDrag( true, true ) === true, "drag reopen on cancel" )
assert( H.shouldReopenAfterDrag( false, true ) === false, "drag stay closed on end" )
assert( H.shouldReopenAfterDrag( true, false ) === false, "drag reopen needs hidden panel" )
assert( H.cardDragPrepareAllowed( false, false, false ) === true, "drag prepare allowed" )
assert( H.cardDragPrepareAllowed( true, false, false ) === false, "drag blocked while editing kind" )
assert( H.cardDragPrepareAllowed( false, true, false ) === false, "drag blocked after rename click" )
assert( H.cardDragPrepareAllowed( false, false, true ) === false, "drag blocked while panel hidden" )
assert( H.cardPointerPressState().dragStarted === false, "pointer press clears drag" )
assert( H.cardPointerPressState().suppressClick === false, "pointer press clears suppress" )
assert( H.cardPointerMoveDecision( 10, 10, 24, true, false ).startDrag === false, "pointer under threshold" )
assert( H.cardPointerMoveDecision( 20, 10, 24, true, false ).startDrag === true, "pointer meets threshold" )
assert( H.cardPointerMoveDecision( 20, 10, 24, true, false ).suppressClick === true, "pointer drag suppresses click" )
assert( H.cardPointerMoveDecision( 100, 100, 24, false, false ).startDrag === false, "pointer move blocked while rename" )
assert( H.cardPointerMoveDecision( 100, 100, 24, true, true ).startDrag === false, "pointer move ignored if drag started" )
assert( H.shouldSelectOnCardClick( false ) === true, "click selects when not dragging" )
assert( H.shouldSelectOnCardClick( true ) === false, "click ignored after drag start" )
assert( H.shouldRestoreBarKeyFocusAfterCardSelect( false ) === true, "restore focus after select" )
assert( H.shouldRestoreBarKeyFocusAfterCardSelect( true ) === false, "keep focus while still renaming" )
assert( H.shouldBlockCardDragAfterKindCommit( true ) === true, "block drag after rename commit click" )
assert( H.shouldBlockCardDragAfterKindCommit( false ) === false, "no drag block on normal click" )
const textMime = H.dragMimeData( "text", "hello drag", "", function ( p ) { return "file://" + p } )
assert( textMime["text/plain"] === "hello drag", "drag mime text/plain" )
assert( textMime["text/plain;charset=utf-8"] === "hello drag", "drag mime text charset" )
const imgMime = H.dragMimeData( "image", "", "/tmp/spaced clip.png", function ( p ) {
  return "file://" + p.split( "/" ).map( encodeURIComponent ).join( "/" )
} )
assert( imgMime["image/png"] === "file:///tmp/spaced%20clip.png", "drag mime image url" )
assert( imgMime["text/uri-list"] === "file:///tmp/spaced%20clip.png\r\n", "drag mime uri-list" )

assert( H.isOmapasteImageRef( "/home/paulkim/.local/state/omapaste/qml-images/abc.png" ) === true, "omapaste image ref path" )
assert( H.isOmapasteImageRef( "file:///home/paulkim/.local/state/omapaste/qml-images/abc.png" ) === true, "omapaste image ref uri" )
assert( H.normalizeEntry( { type: "text", text: "/home/paulkim/.local/state/omapaste/qml-images/abc.png", hash: "x" } ) === null, "normalize rejects omapaste path text" )
var gnomeUri = "copy\nfile:///home/paulkim/.local/state/omapaste/qml-images/abc.png"
assert( H.isOmapasteImageRef( gnomeUri ) === true, "omapaste gnome copy block" )
assert( H.normalizeEntry( { type: "text", text: gnomeUri, hash: "x" } ) === null, "normalize rejects gnome uri block" )
assert( H.isOmapasteImageRef( "hello\nfile:///home/paulkim/.local/state/omapaste/qml-images/abc.png" ) === false, "mixed text not omapaste ref" )
assert( H.isOmapasteImageRef( "https://example.com/foo.png" ) === false, "url path not omapaste ref" )
assert( H.isOmapasteImageRef( "291fe4d0dc9dbd521d385f3bc90ec500d3c8898546ed3e721e1b5e59fa99f7ec.png" ) === true, "omapaste hash basename" )
assert( H.normalizeEntry( { type: "text", text: "291fe4d0dc9dbd521d385f3bc90ec500d3c8898546ed3e721e1b5e59fa99f7ec.png", hash: "x" } ) === null, "normalize rejects hash basename" )
var encUri = "file://%2Fhome%2Fpaulkim%2F.local%2Fstate%2Fomapaste%2Fqml-images%2Fabc.png"
assert( H.isOmapasteImageRef( encUri ) === true, "encoded file uri ref" )
assert( H.pruneOmapasteImageRefClips( [ { type: "text", text: encUri, hash: "x" }, { type: "text", text: "ok", hash: "y" } ] ).length === 1, "prune encoded uri clip" )
assert( H.isManagedImagePath( "/home/u/.local/state/omapaste/qml-images/abc.png", "/home/u/.local/state/omapaste/qml-images" ) === true, "managed image path ok" )
assert( H.isManagedImagePath( "/home/u/.ssh/id_rsa", "/home/u/.local/state/omapaste/qml-images" ) === false, "managed image path rejects escape" )
assert( H.isManagedImagePath( "/home/u/.local/state/omapaste/qml-images/../secrets", "/home/u/.local/state/omapaste/qml-images" ) === false, "managed image path rejects dotdot" )
assert( H.managedImagePathsOnly( [ "/home/u/.local/state/omapaste/qml-images/a.png", "/tmp/x" ], "/home/u/.local/state/omapaste/qml-images" ).length === 1, "managed paths filter" )

// --- parseHistory ---
assert( H.parseHistory( "not-json" ).length === 0, "parseHistory bad json" )
assert( H.parseHistory( JSON.stringify( [ { type: "text", text: "z", hash: "hz" } ] ) ).length === 1, "parseHistory ok" )

// --- Demo seeding opt-in ---
assert( H.shouldSeedDemo( undefined ) === false, "demo seed disabled by default" )
assert( H.shouldSeedDemo( "" ) === false, "demo seed disabled on empty string" )
assert( H.shouldSeedDemo( "0" ) === false, "demo seed disabled on 0" )
assert( H.shouldSeedDemo( "true" ) === false, "demo seed requires exact 1" )
assert( H.shouldSeedDemo( "1" ) === true, "demo seed enabled on 1" )

// --- Pinboards ---
assert( H.normalizeBoardName( "  Work  " ) === "Work", "board name trims" )
assert( H.normalizeBoardName( "Clipboard" ) === "", "board rejects reserved Clipboard" )
assert( H.normalizeBoardName( "History" ) === "", "board rejects reserved History" )
assert( H.normalizeBoardName( "a".repeat( 40 ) ).length === 24, "board name caps at 24" )

let pinHist = [
  H.normalizeEntry( { type: "text", text: "first clip", hash: "hp1", ts: now, keep: "1d" } ),
  H.normalizeEntry( { type: "text", text: "second clip", hash: "hp2", ts: now - 10, keep: "1d" } )
]
pinHist = H.pinEntryToBoard( pinHist, 0, "Pinned", now + 1 )
assert( pinHist.length === 3, "pin keeps original clip in clipboard history" )
assert( pinHist[0].board === "Pinned" && pinHist[0].keep === "forever" && pinHist[0].keep_until === null, "pinned clip never expires" )
assert( !H.isExpired( { type: "text", text: "x", hash: "hx", board: "Pinned", keep_until: now - 100 }, now ), "pinned clip exempt from expiry" )
assert( H.isPinnedTo( pinHist, pinHist[1], "Pinned" ) === true, "isPinnedTo detects pinned match" )
assert( H.countForBoard( pinHist, "", now ) === 2, "countForBoard clipboard" )
assert( H.countForBoard( pinHist, "Pinned", now ) === 1, "countForBoard Pinned" )

// Cap only evicts unpinned clipboard clips, never pinned clips
let cappedHist = H.addEntry( pinHist, { type: "text", text: "third clip", hash: "hp3", ts: now + 2 }, 2, "1d" )
assert( H.countForBoard( cappedHist, "", now + 2 ) === 2, "capHistory caps clipboard to max_items" )
assert( H.countForBoard( cappedHist, "Pinned", now + 2 ) === 1, "capHistory preserves pinned clips" )

// Display rows filter by board and mark pinned clips in clipboard view
const clipRows = H.displayRows( pinHist, "", 40, now, "" )
assert( clipRows.length === 2, "displayRows clipboard excludes pinned clones" )
assert( clipRows[0].pinned === true && clipRows[1].pinned === false, "displayRows marks pinned state on clipboard cards" )
const pinnedRows = H.displayRows( pinHist, "", 40, now, "Pinned" )
assert( pinnedRows.length === 1 && pinnedRows[0].board === "Pinned", "displayRows shows only target pinboard" )

// Toggle pin unpins when already pinned
const toggledOff = H.togglePinEntry( pinHist, 1, "Pinned", now + 3 )
assert( H.countForBoard( toggledOff, "Pinned", now + 3 ) === 0, "togglePinEntry unpins from clipboard" )
assert( H.countForBoard( toggledOff, "", now + 3 ) === 2, "togglePinEntry preserves clipboard entry" )

// Rename & delete board
const renamedHist = H.renameBoardInHistory( pinHist, "Pinned", "Snippets" )
assert( H.countForBoard( renamedHist, "Snippets", now ) === 1 && H.countForBoard( renamedHist, "Pinned", now ) === 0, "renameBoardInHistory moves clips" )
const removedBoardHist = H.removeBoardFromHistory( renamedHist, "Snippets" )
assert( H.countForBoard( removedBoardHist, "Snippets", now ) === 0 && H.countForBoard( removedBoardHist, "", now ) === 2, "removeBoardFromHistory keeps clipboard" )
assert( H.parsePinboards( "", renamedHist ).indexOf( "Snippets" ) >= 0, "parsePinboards merges boards present in history" )

// Stable object-based pinning after unpin shifts history indices
const pickerTarget = pinHist[1]
const afterUnpin = H.unpinEntryFromBoard( pinHist, pickerTarget, "Pinned" )
const afterRepinWork = H.pinEntryObjectToBoard( afterUnpin, pickerTarget, "Work", now + 4 )
assert( afterRepinWork[0].hash === pickerTarget.hash && afterRepinWork[0].board === "Work", "pinEntryObjectToBoard pins same clip after unpin" )
assert( H.normalizePinboards( [ "constructor", "Pinned" ], [] ).indexOf( "constructor" ) >= 0, "normalizePinboards handles prototype property names" )
const emojiBoard = H.normalizeBoardName( "a".repeat( 23 ) + "📌extra" )
assert( emojiBoard === "a".repeat( 23 ) + "📌", "board name truncates at Unicode code-point boundary" )
assert( Buffer.from( emojiBoard, "utf8" ).toString( "utf8" ) === emojiBoard, "board name has no lone surrogate" )
assert(
  H.entryKey( { type: "text", text: "z", board: "a:text" } ) !== H.entryKey( { type: "text", text: "text:z", board: "a" } ),
  "entryKey tuple avoids delimiter collision across boards"
)

// Multi-select picks and paste grouping
const same = ( a, b ) => JSON.stringify( a ) === JSON.stringify( b )
const cards = [ "new", "b", "c", "old" ]
assert( same( H.rangePick( cards, 0, 2, [] ), [ "c", "b", "new" ] ), "rangePick pastes in copied order" )
assert( same( H.rangePick( cards, 2, 0, [] ), [ "c", "b", "new" ] ), "rangePick order ignores direction" )
assert( same( H.rangePick( cards, 1, 1, [ "old" ] ), [ "old" ] ), "rangePick back to the start keeps only earlier marks" )
assert( same( H.rangePick( cards, 1, 2, [ "old", "b" ] ), [ "old", "c", "b" ] ), "rangePick adds to earlier marks" )
assert( same( H.togglePick( [ "c" ], "new" ), [ "c", "new" ] ), "togglePick keeps marking order" )
assert( same( H.togglePick( [ "c", "new" ], "c" ), [ "new" ] ), "togglePick unmarks" )
const textRow = ( t ) => ( { entryType: "text", fullText: t } )
const imageRow = { entryType: "image", path: "/x.png", mime: "image/png", hash: "hx" }
assert(
  same( H.pasteParts( [ textRow( "one" ), textRow( "two" ), imageRow, textRow( "three" ) ] ), [
    { type: "text", text: "one\ntwo" },
    { type: "image", path: "/x.png", mime: "image/png", hash: "hx" },
    { type: "text", text: "three" }
  ] ),
  "pasteParts joins neighbouring text and keeps images separate"
)

if ( failed ) {
  console.error( `\n${failed} failure(s)` )
  process.exit( 1 )
}
console.log( "\nAll History/Config parity checks passed." )
