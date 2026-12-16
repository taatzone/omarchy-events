.pragma library

// Events are stored as a JSON list:
//   [{ "id": "m4x1k2-7f3a9c", "title": "Sam", "kind": "birthday",
//      "date": "1994-03-14", "time": "", "repeat": "year" }, ...]
//
// kind    "birthday", "anniversary", "meeting" or "reminder"
// date    "YYYY-MM-DD". A birthday or anniversary without a known year is
//         kept in the year 1604, as Apple's Calendar keeps them.
// time    "HH:MM" (24-hour, local time), or "" for an all-day event
// repeat  "none", "year", "month" or "week"
// minutes optional length of a timed event; 60 when absent
//
// A repeat on the 31st falls on the last day of shorter months, and one on
// 29 February on the 28th in other years, the same as the calendar event the
// sync script writes for it (RRULE with BYSETPOS=-1).
//
// The file can be edited by hand: anything that isn't a JSON list is an error
// and the file is left alone, and every entry a change doesn't touch
// (including ones that can't be shown) is written back exactly as it was.
//
// Keep the rules here in step with bin/omarchy-events-caldav, which reads the
// same file to write the calendar events.

var MAX_ITEMS = 200
var MAX_TITLE = 80
var MAX_FILE_CHARS = 1000000
var NO_YEAR = 1604
var ID_PATTERN = /^[A-Za-z0-9_-]{1,64}$/
var KINDS = ["birthday", "anniversary", "meeting", "reminder"]
var REPEATS = ["none", "year", "month", "week"]

function hash(s) {
  var h = 0x811c9dc5
  for (var i = 0; i < s.length; i++) {
    h ^= s.charCodeAt(i)
    h = Math.imul(h, 0x01000193) >>> 0
  }
  return h.toString(36)
}

function newId(now, random) {
  var r = Math.floor((random === undefined ? Math.random() : random) * 0x7fffffff)
  return Math.max(0, Math.floor(now)).toString(36) + "-" + r.toString(36)
}

function parseFile(raw) {
  var text = raw === undefined || raw === null ? "" : String(raw)
  if (text.length > MAX_FILE_CHARS) return { ok: false, error: "tooLarge" }
  if (text.trim() === "") return { ok: true, entries: [] }
  var data
  try { data = JSON.parse(text) } catch (e) { return { ok: false, error: "invalid" } }
  if (!Array.isArray(data)) return { ok: false, error: "invalid" }
  return { ok: true, entries: data }
}

function serialise(entries) {
  return JSON.stringify(entries, null, 2) + "\n"
}

// ---- Dates, as plain calendar days: a day number counts days since
// 1970-01-01 in the proleptic Gregorian calendar, so no time zone or
// daylight-saving change can move an event to another day.

function daysInMonth(y, m) {   // m: 1-12
  var t = new Date(Date.UTC(2000, m, 0))
  t.setUTCFullYear(y, m, 0)
  return t.getUTCDate()
}

function dayNumber(y, m, d) {
  var t = new Date(Date.UTC(2000, 0, 1))
  t.setUTCFullYear(y, m - 1, d)
  return Math.round(t.getTime() / 86400000)
}

function fromDayNumber(n) {
  var t = new Date(n * 86400000)
  return { y: t.getUTCFullYear(), m: t.getUTCMonth() + 1, d: t.getUTCDate() }
}

// "YYYY-MM-DD" -> { y, m, d }, or null for anything that isn't a real date
// between the years 1600 and 9999.
function parseDate(s) {
  var m = /^(\d{4})-(\d{2})-(\d{2})$/.exec(typeof s === "string" ? s.trim() : "")
  if (!m) return null
  var y = Number(m[1]), mo = Number(m[2]), d = Number(m[3])
  if (y < 1600 || mo < 1 || mo > 12 || d < 1 || d > daysInMonth(y, mo)) return null
  return { y: y, m: mo, d: d }
}

// What the form takes: "YYYY-MM-DD", or "MM-DD" for a birthday or
// anniversary whose year isn't known.
function parseFormDate(s, kind) {
  var text = typeof s === "string" ? s.trim() : ""
  var m = /^(\d{2})-(\d{2})$/.exec(text)
  if (m && (kind === "birthday" || kind === "anniversary")) return parseDate(NO_YEAR + "-" + text)
  return parseDate(text)
}

// "HH:MM" or "H:MM" -> minutes after midnight; "" -> -1 (all day); else null.
function parseTime(s) {
  var text = typeof s === "string" ? s.trim() : ""
  if (text === "") return -1
  var m = /^(\d{1,2}):(\d{2})$/.exec(text)
  if (!m) return null
  var h = Number(m[1]), min = Number(m[2])
  if (h > 23 || min > 59) return null
  return h * 60 + min
}

function pad(n, width) {
  var s = String(n)
  while (s.length < width) s = "0" + s
  return s
}

function formatDate(date) {
  return pad(date.y, 4) + "-" + pad(date.m, 2) + "-" + pad(date.d, 2)
}

function formatTime(minutes) {
  return minutes < 0 ? "" : pad(Math.floor(minutes / 60), 2) + ":" + pad(minutes % 60, 2)
}

// A JS Date's local calendar day as { y, m, d }.
function localDay(jsDate) {
  return { y: jsDate.getFullYear(), m: jsDate.getMonth() + 1, d: jsDate.getDate() }
}

// The date `months` months after start, on start's day of the month or the
// month's last day if it is shorter.
function addMonths(start, months) {
  var index = start.m - 1 + months
  var y = start.y + Math.floor(index / 12)
  var m = ((index % 12) + 12) % 12 + 1
  return { y: y, m: m, d: Math.min(start.d, daysInMonth(y, m)) }
}

// The first occurrence on or after `today` (both { y, m, d }); for an event
// that doesn't repeat, its date, even when that has passed.
function nextOccurrence(start, repeat, today) {
  var s = dayNumber(start.y, start.m, start.d)
  var t = dayNumber(today.y, today.m, today.d)
  if (s >= t || repeat === "none") return start
  if (repeat === "week") return fromDayNumber(s + Math.ceil((t - s) / 7) * 7)
  var step = repeat === "year" ? 12 : 1
  var months = (today.y - start.y) * 12 + (today.m - start.m)
  var k = Math.max(0, Math.floor(months / step) - 1)
  var date = addMonths(start, k * step)
  while (dayNumber(date.y, date.m, date.d) < t) date = addMonths(start, ++k * step)
  return date
}

// ---- Entries

function cleanTitle(value) {
  return String(value === undefined || value === null ? "" : value).replace(/\s+/g, " ").trim()
}

// The event an entry shows as, or null for one that can't be shown.
function itemOf(entry) {
  if (!entry || typeof entry !== "object") return null
  var title = typeof entry.title === "string" ? cleanTitle(entry.title).slice(0, MAX_TITLE) : ""
  if (title === "" || KINDS.indexOf(entry.kind) < 0 || REPEATS.indexOf(entry.repeat) < 0) return null
  var date = parseDate(entry.date)
  if (!date) return null
  var time = entry.time === undefined || entry.time === null ? -1 : parseTime(entry.time)
  if (time === null) return null
  return { title: title, kind: entry.kind, date: date, time: time, repeat: entry.repeat,
           noYear: date.y === NO_YEAR }
}

// An entry's own id when it has a valid one, else one derived from its
// content, the same in every bar; repeats get a suffix.
function idsOf(entries) {
  var ids = []
  var seen = {}
  for (var i = 0; i < entries.length; i++) {
    var item = itemOf(entries[i])
    if (!item) { ids.push(null); continue }
    var raw = entries[i].id
    var id = typeof raw === "string" && ID_PATTERN.test(raw) ? raw
      : "h" + hash([item.title, item.kind, formatDate(item.date), item.time, item.repeat].join("\n"))
    var base = id
    for (var k = 2; Object.prototype.hasOwnProperty.call(seen, id); k++) id = base.slice(0, 60) + "-" + k
    seen[id] = true
    ids.push(id)
  }
  return ids
}

// The events to show, in file order, at most MAX_ITEMS. `schedule` adds the dates.
function view(entries) {
  var ids = idsOf(entries)
  var items = []
  for (var i = 0; i < entries.length && items.length < MAX_ITEMS; i++) {
    if (ids[i] === null) continue
    var item = itemOf(entries[i])
    item.id = ids[i]
    items.push(item)
  }
  return items
}

// The events with their next occurrence, soonest first, past one-off events
// last (most recent first). Adds { next, days, past, age }: days from today
// to `next`, and for a birthday or anniversary with a known year, the age or
// number of years it turns on `next` (0 when unknown).
function schedule(items, today) {
  var t = dayNumber(today.y, today.m, today.d)
  var out = []
  for (var i = 0; i < items.length; i++) {
    var it = items[i]
    var next = nextOccurrence(it.date, it.repeat, today)
    var days = dayNumber(next.y, next.m, next.d) - t
    var yearly = it.repeat === "year" && (it.kind === "birthday" || it.kind === "anniversary")
    out.push({ id: it.id, title: it.title, kind: it.kind, date: it.date, time: it.time, repeat: it.repeat,
               noYear: it.noYear, next: next, days: days, past: days < 0,
               age: yearly && !it.noYear ? next.y - it.date.y : 0 })
  }
  out.sort(function(a, b) {
    if (a.past !== b.past) return a.past ? 1 : -1
    if (a.past) return b.days - a.days
    return a.days - b.days || a.time - b.time || (a.title < b.title ? -1 : a.title > b.title ? 1 : 0)
  })
  return out
}

// The repeat a kind starts with in the form.
function defaultRepeat(kind) {
  return kind === "birthday" || kind === "anniversary" ? "year" : "none"
}

// Adds an event from the form's text. Returns { ok: true, entries } or
// { ok: false, error }: "title", "kind", "date", "time", "repeat" (that field
// isn't valid) or "full" (MAX_ITEMS already kept; nothing is ever dropped).
function add(entries, input, now, id) {
  var title = cleanTitle(input && input.title).slice(0, MAX_TITLE)
  if (title === "") return { ok: false, error: "title" }
  if (KINDS.indexOf(input.kind) < 0) return { ok: false, error: "kind" }
  var date = parseFormDate(input.date, input.kind)
  if (!date) return { ok: false, error: "date" }
  var time = parseTime(input.time)
  if (time === null) return { ok: false, error: "time" }
  if (REPEATS.indexOf(input.repeat) < 0) return { ok: false, error: "repeat" }
  var count = 0
  var ids = idsOf(entries)
  var taken = {}
  for (var i = 0; i < ids.length; i++) if (ids[i] !== null) { count++; taken[ids[i]] = true }
  if (count >= MAX_ITEMS) return { ok: false, error: "full" }
  var fresh = id || newId(now)
  while (Object.prototype.hasOwnProperty.call(taken, fresh)) fresh = newId(now)
  var entry = { id: fresh, title: title, kind: input.kind, date: formatDate(date),
                time: formatTime(time), repeat: input.repeat }
  return { ok: true, entries: entries.concat([entry]) }
}

// Removes the event with this id; the same array if none has it.
function remove(entries, id) {
  var ids = idsOf(entries)
  for (var i = 0; i < ids.length; i++)
    if (ids[i] !== null && ids[i] === id) return entries.slice(0, i).concat(entries.slice(i + 1))
  return entries
}
