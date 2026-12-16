# Run with: python3 -I tests/test_google.py
#
# Sets up and syncs against a fake Google (token endpoint and Calendar API)
# on localhost: the browser sign-in, creating the calendar, and pushing,
# changing and deleting events. Uses a scratch XDG directory and a fake
# keyring, so it touches nothing of yours.
import http.server
import importlib.machinery
import importlib.util
import json
import os
import shutil
import sys
import tempfile
import threading
import unittest
import urllib.parse
import urllib.request

HERE = os.path.dirname(os.path.abspath(__file__))
TMP = tempfile.mkdtemp(prefix="omarchy-events-test-")
os.environ["XDG_CONFIG_HOME"] = os.path.join(TMP, "config")
os.environ["XDG_STATE_HOME"] = os.path.join(TMP, "state")
os.environ["TZ"] = "Asia/Dubai"

_loader = importlib.machinery.SourceFileLoader("caldav", os.path.join(HERE, "..", "bin", "omarchy-events-caldav"))
_spec = importlib.util.spec_from_loader("caldav", _loader)
C = importlib.util.module_from_spec(_spec)
_loader.exec_module(C)

CLIENT = "123-abc.apps.googleusercontent.com"


class FakeGoogle(http.server.BaseHTTPRequestHandler):
    calendars = {}          # id -> {"summary", "events": {id: body}}
    deleted = set()         # (calendar, event id): taken ids, as Google keeps them
    log = []
    revoked = []

    def _send(self, status, body=None):
        data = json.dumps(body).encode() if body is not None else b""
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def _body(self):
        n = int(self.headers.get("Content-Length", 0))
        return self.rfile.read(n).decode()

    def _authed(self):
        return self.headers.get("Authorization") == "Bearer access-1"

    def do_POST(self):
        body = self._body()
        path = urllib.parse.urlsplit(self.path).path
        FakeGoogle.log.append(("POST", path))
        if path == "/token":
            form = urllib.parse.parse_qs(body)
            if form.get("client_secret") != ["s3cret"] or form.get("client_id") != [CLIENT]:
                return self._send(401, {"error": "invalid_client"})
            if form["grant_type"] == ["authorization_code"]:
                if form.get("code") != ["the-code"] or not form.get("code_verifier"):
                    return self._send(400, {"error": "invalid_grant"})
                return self._send(200, {"access_token": "access-1", "refresh_token": "refresh-1"})
            if form.get("refresh_token") != ["refresh-1"]:
                return self._send(400, {"error": "invalid_grant"})
            return self._send(200, {"access_token": "access-1"})
        if path == "/revoke":
            FakeGoogle.revoked.append(urllib.parse.parse_qs(body)["token"][0])
            return self._send(200, {})
        if not self._authed():
            return self._send(401, {})
        parts = path.split("/")
        if path == "/calendar/v3/calendars":
            cid = "cal%d@group.calendar.google.com" % (len(FakeGoogle.calendars) + 1)
            FakeGoogle.calendars[cid] = {"summary": json.loads(body)["summary"], "events": {}}
            return self._send(200, {"id": cid})
        if len(parts) == 6 and parts[5] == "events":
            cal = FakeGoogle.calendars.get(urllib.parse.unquote(parts[4]))
            ev = json.loads(body)
            if cal is None:
                return self._send(404, {})
            if ev["id"] in cal["events"] or (parts[4], ev["id"]) in FakeGoogle.deleted:
                return self._send(409, {"error": {"message": "duplicate"}})
            cal["events"][ev["id"]] = ev
            return self._send(200, ev)
        self._send(404, {})

    def do_PUT(self):
        body = self._body()
        path = urllib.parse.urlsplit(self.path).path
        FakeGoogle.log.append(("PUT", path))
        if not self._authed():
            return self._send(401, {})
        parts = path.split("/")
        cal = FakeGoogle.calendars.get(urllib.parse.unquote(parts[4]))
        if cal is None or parts[6] not in cal["events"]:
            return self._send(404, {})
        cal["events"][parts[6]] = json.loads(body)
        self._send(200, {})

    def do_GET(self):
        path = urllib.parse.urlsplit(self.path).path
        if not self._authed():
            return self._send(401, {})
        cid = urllib.parse.unquote(path.split("/")[4])
        self._send(200 if cid in FakeGoogle.calendars else 404, {"id": cid})

    def do_DELETE(self):
        path = urllib.parse.urlsplit(self.path).path
        FakeGoogle.log.append(("DELETE", path))
        if not self._authed():
            return self._send(401, {})
        parts = path.split("/")
        cal = FakeGoogle.calendars.get(urllib.parse.unquote(parts[4]))
        if cal is None or parts[6] not in cal["events"]:
            return self._send(404, {})
        del cal["events"][parts[6]]
        FakeGoogle.deleted.add((parts[4], parts[6]))
        self._send(204)

    def log_message(self, *a):
        pass


server = http.server.ThreadingHTTPServer(("127.0.0.1", 0), FakeGoogle)
threading.Thread(target=server.serve_forever, daemon=True).start()
BASE = "http://127.0.0.1:%d" % server.server_address[1]
C.GOOGLE_TOKEN = BASE + "/token"
C.GOOGLE_REVOKE = BASE + "/revoke"
C.GOOGLE_API = BASE + "/calendar/v3"
C.GOOGLE_ORIGINS = {C.origin_of(BASE)}

# A fake keyring and terminal.
KEYRING = {}
C.password_store = lambda user, pw: KEYRING.__setitem__(user, pw) or True
C.password_lookup = lambda user: KEYRING.get(user)
C.password_clear = lambda user: KEYRING.pop(user, None)
C.subprocess.run = lambda *a, **k: None          # no omarchy-shell ping
ANSWERS = []
C.ask = lambda prompt, default="": ANSWERS.pop(0) if ANSWERS else default
C.getpass.getpass = lambda prompt="": "s3cret"
BROWSER = {"code": "the-code"}


def fake_browser(url):
    """Plays Google's consent page: checks the request and calls the loopback address."""
    q = urllib.parse.parse_qs(urllib.parse.urlsplit(url).query)
    assert url.startswith("https://accounts.google.com/o/oauth2/v2/auth?")
    assert q["scope"] == ["https://www.googleapis.com/auth/calendar.app.created"]
    assert q["code_challenge_method"] == ["S256"] and q["access_type"] == ["offline"]
    assert q["redirect_uri"][0].startswith("http://127.0.0.1:")
    back = q["redirect_uri"][0] + "/?" + urllib.parse.urlencode({"code": BROWSER["code"], "state": q["state"][0]})

    def go():
        # A stray request with the wrong state must be ignored.
        urllib.request.urlopen(q["redirect_uri"][0] + "/?code=evil&state=wrong", timeout=5).read()
        urllib.request.urlopen(back, timeout=5).read()
    threading.Thread(target=go, daemon=True).start()


C.open_browser = fake_browser


def events_file(entries):
    path = os.path.join(TMP, "events.json")
    with open(path, "w") as f:
        json.dump(entries, f)
    return path


def run_sync(entries):
    out = []
    C.emit = lambda **kw: out.append(kw)
    C.cmd_sync(events_file(entries))
    return out[-1]


BDAY = {"id": "a1", "title": "Sam", "kind": "birthday", "date": "1990-03-14", "time": "", "repeat": "year"}
MEET = {"id": "a2", "title": "Standup", "kind": "meeting", "date": "2026-12-16", "time": "09:30", "repeat": "week"}
NOYEAR = {"id": "a3", "title": "Mum", "kind": "birthday", "date": "1604-02-29", "time": "", "repeat": "year"}


class Google(unittest.TestCase):
    def test_1_setup_signs_in_and_creates_the_calendar(self):
        ANSWERS[:] = ["2", CLIENT]
        self.assertEqual(C.cmd_setup(), 0)
        cfg = C.load_config()
        self.assertEqual(cfg["provider"], "google")
        self.assertEqual(cfg["calendar_id"], "cal1@group.calendar.google.com")
        self.assertEqual(json.loads(KEYRING["google:" + CLIENT]), {"client_secret": "s3cret", "refresh_token": "refresh-1"})
        with open(C.CONFIG_FILE) as f:
            self.assertNotIn("refresh", f.read())          # never in the file
        self.assertEqual(FakeGoogle.calendars["cal1@group.calendar.google.com"]["summary"], "Events")

    def test_2_sync_pushes_events(self):
        r = run_sync([BDAY, MEET, NOYEAR])
        self.assertEqual((r["status"], r["pushed"], r["server"]), ("ok", 3, "google"))
        evs = FakeGoogle.calendars["cal1@group.calendar.google.com"]["events"]
        bday = evs[C.google_event_id("a1")]
        self.assertEqual(bday["start"], {"date": "1990-03-14"})
        self.assertEqual(bday["recurrence"], ["RRULE:FREQ=YEARLY"])
        self.assertEqual(bday["reminders"]["overrides"], [{"method": "popup", "minutes": 900}])
        meet = evs[C.google_event_id("a2")]
        self.assertEqual(meet["start"], {"dateTime": "2026-12-16T09:30:00", "timeZone": "Asia/Dubai"})
        self.assertEqual(meet["reminders"]["overrides"][0]["minutes"], 15)
        mum = evs[C.google_event_id("a3")]
        self.assertEqual(mum["start"], {"date": "2000-02-29"})
        self.assertEqual(mum["recurrence"], ["RRULE:FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=28,29;BYSETPOS=-1"])

    def test_3_nothing_changed_means_no_requests(self):
        FakeGoogle.log.clear()
        r = run_sync([BDAY, MEET, NOYEAR])
        self.assertEqual(r["pushed"], 0)
        self.assertEqual(FakeGoogle.log, [])

    def test_4_change_and_delete(self):
        r = run_sync([dict(BDAY, title="Sam Smith"), MEET])
        self.assertEqual((r["pushed"], r["deleted"]), (1, 1))
        evs = FakeGoogle.calendars["cal1@group.calendar.google.com"]["events"]
        self.assertIn("Sam Smith", evs[C.google_event_id("a1")]["summary"])
        self.assertNotIn(C.google_event_id("a3"), evs)

    def test_5_readding_a_deleted_event_gets_a_fresh_id(self):
        r = run_sync([dict(BDAY, title="Sam Smith"), MEET, NOYEAR])
        self.assertEqual((r["status"], r["pushed"]), ("ok", 1))
        evs = FakeGoogle.calendars["cal1@group.calendar.google.com"]["events"]
        self.assertIn(C.google_event_id("a3", 1), evs)

    def test_6_only_google_hosts(self):
        for url in ("https://evil.example/token", "https://www.googleapis.com:8443/x", "http://www.googleapis.com/x"):
            with self.assertRaises(C.DavError) as e:
                C.google_api("GET", url)
            self.assertEqual(e.exception.kind, "untrusted")

    def test_7_revoked_sign_in_asks_to_reconnect(self):
        KEYRING["google:" + CLIENT] = json.dumps({"client_secret": "s3cret", "refresh_token": "old"})
        r = run_sync([MEET])
        self.assertEqual((r["status"], r["error"]), ("error", "auth"))
        KEYRING["google:" + CLIENT] = json.dumps({"client_secret": "s3cret", "refresh_token": "refresh-1"})

    def test_8_disconnect_revokes_and_forgets(self):
        out = []
        C.emit = lambda **kw: out.append(kw)
        C.cmd_disconnect()
        self.assertEqual(FakeGoogle.revoked, ["refresh-1"])
        self.assertNotIn("google:" + CLIENT, KEYRING)
        self.assertIsNone(C.load_config())

    def test_event_ids_are_valid_for_google(self):
        for eid in ("a", "m4x1k2-7f3a9c", "h12d5xl8", "x" * 64):
            self.assertRegex(C.google_event_id(eid), r"^[0-9a-v]{5,1024}$")
        self.assertNotEqual(C.google_event_id("a1"), C.google_event_id("a1", 1))


if __name__ == "__main__":
    try:
        unittest.main()
    finally:
        shutil.rmtree(TMP, ignore_errors=True)
