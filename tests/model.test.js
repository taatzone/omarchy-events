// Run with: node tests/model.test.js
const fs = require("fs")
const path = require("path")
const assert = require("assert")
const { execFileSync } = require("child_process")

const source = fs.readFileSync(path.join(__dirname, "..", "Model.js"), "utf8").replace(/^\.pragma library\s*/, "")
const M = new Function(source + "\nreturn { parseFile, serialise, parseDate, parseFormDate, parseTime, formatDate, nextOccurrence, view, schedule, add, remove, idsOf, defaultRepeat, MAX_ITEMS, NO_YEAR }")()

let passed = 0
function test(name, fn) {
  try { fn(); passed++ } catch (e) { console.error("FAIL " + name + "\n  " + e.message); process.exitCode = 1 }
}

const D = s => M.parseDate(s)
const next = (start, repeat, today) => M.formatDate(M.nextOccurrence(D(start), repeat, D(today)))

test("dates are strict", () => {
  assert.deepStrictEqual(D("2026-12-16"), { y: 2026, m: 12, d: 16 })
  assert.deepStrictEqual(D("1604-02-29"), { y: 1604, m: 2, d: 29 })
  for (const bad of ["2026-02-29", "2026-13-01", "1599-12-31", "2026-1-5", "16/12/2026", "", null, " x"])
    assert.strictEqual(D(bad), null, String(bad))
})

test("form dates take MM-DD only for birthdays and anniversaries", () => {
  assert.deepStrictEqual(M.parseFormDate("03-14", "birthday"), { y: 1604, m: 3, d: 14 })
  assert.deepStrictEqual(M.parseFormDate("02-29", "anniversary"), { y: 1604, m: 2, d: 29 })
  assert.strictEqual(M.parseFormDate("03-14", "meeting"), null)
  assert.deepStrictEqual(M.parseFormDate("1990-03-14", "birthday"), { y: 1990, m: 3, d: 14 })
})

test("times", () => {
  assert.strictEqual(M.parseTime(""), -1)
  assert.strictEqual(M.parseTime("9:05"), 545)
  assert.strictEqual(M.parseTime("23:59"), 1439)
  for (const bad of ["24:00", "12:60", "12", "noon", "1:2"]) assert.strictEqual(M.parseTime(bad), null, bad)
})

test("yearly, including 29 February and unknown years", () => {
  assert.strictEqual(next("1990-03-14", "year", "2026-12-16"), "2027-03-14")
  assert.strictEqual(next("1990-12-16", "year", "2026-12-16"), "2026-12-16")
  assert.strictEqual(next("2000-02-29", "year", "2026-01-01"), "2026-02-28")
  assert.strictEqual(next("2000-02-29", "year", "2027-03-01"), "2028-02-29")
  assert.strictEqual(next("1604-07-04", "year", "2026-12-16"), "2027-07-04")
})

test("monthly on the 31st falls on the last day", () => {
  assert.strictEqual(next("2026-01-31", "month", "2026-02-01"), "2026-02-28")
  assert.strictEqual(next("2026-01-31", "month", "2026-03-01"), "2026-03-31")
  assert.strictEqual(next("2026-01-30", "month", "2026-04-01"), "2026-04-30")
})

test("weekly and once", () => {
  assert.strictEqual(next("2026-12-02", "week", "2026-12-16"), "2026-12-16")
  assert.strictEqual(next("2026-12-01", "week", "2026-12-16"), "2026-12-22")
  assert.strictEqual(next("2026-11-01", "none", "2026-12-16"), "2026-11-01")
})

test("schedule: soonest first, past last, ages", () => {
  const items = M.view([
    { id: "a", title: "Old", kind: "meeting", date: "2026-11-01", time: "10:00", repeat: "none" },
    { id: "b", title: "Sam", kind: "birthday", date: "1990-12-17", time: "", repeat: "year" },
    { id: "c", title: "Standup", kind: "meeting", date: "2026-12-16", time: "09:30", repeat: "week" },
    { id: "d", title: "Mum", kind: "birthday", date: "1604-12-20", time: "", repeat: "year" },
  ])
  const s = M.schedule(items, D("2026-12-16"))
  assert.deepStrictEqual(s.map(x => x.id), ["c", "b", "d", "a"])
  assert.strictEqual(s[1].age, 36)
  assert.strictEqual(s[2].age, 0)       // unknown year
  assert.strictEqual(s[3].past, true)
  assert.strictEqual(s[0].time, 570)
})

test("add validates and keeps other entries as they were", () => {
  const keep = [{ weird: true }]
  const r = M.add(keep, { title: "  Sam  ", kind: "birthday", date: "03-14", time: "", repeat: "year" }, 1000, "x1")
  assert.ok(r.ok)
  assert.deepStrictEqual(r.entries, [{ weird: true }, { id: "x1", title: "Sam", kind: "birthday", date: "1604-03-14", time: "", repeat: "year" }])
  assert.strictEqual(M.add([], { title: "", kind: "meeting", date: "2026-01-01", time: "", repeat: "none" }, 0).error, "title")
  assert.strictEqual(M.add([], { title: "x", kind: "party", date: "2026-01-01", time: "", repeat: "none" }, 0).error, "kind")
  assert.strictEqual(M.add([], { title: "x", kind: "meeting", date: "03-14", time: "", repeat: "none" }, 0).error, "date")
  assert.strictEqual(M.add([], { title: "x", kind: "meeting", date: "2026-01-01", time: "25:00", repeat: "none" }, 0).error, "time")
  assert.strictEqual(M.add([], { title: "x", kind: "meeting", date: "2026-01-01", time: "", repeat: "daily" }, 0).error, "repeat")
})

test("remove by id", () => {
  const e = [{ id: "a", title: "A", kind: "reminder", date: "2026-01-01", time: "", repeat: "none" }, { junk: 1 }]
  assert.deepStrictEqual(M.remove(e, "a"), [{ junk: 1 }])
  assert.strictEqual(M.remove(e, "zz"), e)
})

test("the file must be a list", () => {
  assert.strictEqual(M.parseFile("{}").ok, false)
  assert.strictEqual(M.parseFile("").ok, true)
})

test("titles are kept as plain text", () => {
  const r = M.add([], { title: "<img src=\"https://example.invalid/t\">", kind: "reminder", date: "2026-01-01", time: "", repeat: "none" }, 0, "m")
  assert.strictEqual(M.view(r.entries)[0].title, "<img src=\"https://example.invalid/t\">")
  const qml = fs.readFileSync(path.join(__dirname, "..", "BarWidget.qml"), "utf8")
  // Every Text in the widget is plain text (Label and Caption derive from one).
  const re = /\bText \{/g
  let m, n = 0
  while ((m = re.exec(qml))) {
    n++
    const block = qml.slice(m.index, m.index + 400)
    assert.ok(/textFormat: Text\.PlainText/.test(block), "a Text without PlainText:\n" + block)
  }
  assert.ok(n >= 2)
})

test("the sync script derives the same ids for hand-written entries", () => {
  const entries = [
    { title: "Sam", kind: "birthday", date: "1990-03-14", time: "", repeat: "year" },
    { title: "Café ☕ 🎉", kind: "meeting", date: "2026-12-16", time: "9:30", repeat: "week" },
    { title: "Sam", kind: "birthday", date: "1990-03-14", repeat: "year" },
    { id: "own-id", title: "Mine", kind: "reminder", date: "2026-12-16", time: "", repeat: "none" },
  ]
  const js = M.idsOf(entries)
  const script = path.join(__dirname, "..", "bin", "omarchy-events-caldav")
  const py = execFileSync("python3", ["-I", "-c",
    "import importlib.machinery,importlib.util,json,sys\n" +
    "l=importlib.machinery.SourceFileLoader('c',sys.argv[1]);s=importlib.util.spec_from_loader('c',l);m=importlib.util.module_from_spec(s);l.exec_module(m)\n" +
    "print(json.dumps([e['id'] for e in m.events_of(json.loads(sys.argv[2]))]))",
    script, JSON.stringify(entries)]).toString()
  assert.deepStrictEqual(JSON.parse(py), js)
})

console.log(passed + " passed")
