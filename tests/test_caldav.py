# Run with: python3 -I tests/test_caldav.py
import datetime
import importlib.machinery
import importlib.util
import os
import sys
import unittest

HERE = os.path.dirname(os.path.abspath(__file__))
_loader = importlib.machinery.SourceFileLoader("caldav", os.path.join(HERE, "..", "bin", "omarchy-events-caldav"))
_spec = importlib.util.spec_from_loader("caldav", _loader)
C = importlib.util.module_from_spec(_spec)
_loader.exec_module(C)


def event(**kw):
    base = {"id": "e1", "title": "Sam", "kind": "birthday", "date": "1990-03-14", "time": "", "repeat": "year"}
    base.update(kw)
    return C.events_of([base])[0]


class Ics(unittest.TestCase):
    def test_all_day_birthday(self):
        lines = C.ics(event())
        self.assertIn("DTSTART;VALUE=DATE:19900314", lines)
        self.assertIn("DTEND;VALUE=DATE:19900315", lines)
        self.assertIn("RRULE:FREQ=YEARLY", lines)
        self.assertIn("TRIGGER:PT9H", lines)
        self.assertIn("SUMMARY:\U0001F382 Sam", lines)
        self.assertIn("UID:e1@omarchy-events", lines)

    def test_timed_meeting(self):
        lines = C.ics(event(kind="meeting", date="2026-12-16", time="23:30", repeat="week", minutes=45))
        self.assertIn("DTSTART:20261216T233000", lines)
        self.assertIn("DTEND:20261217T001500", lines)
        self.assertIn("RRULE:FREQ=WEEKLY", lines)
        self.assertIn("TRIGGER:-PT15M", lines)

    def test_end_of_month_rules(self):
        self.assertEqual(C.rrule(event(date="2000-02-29")), "FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=28,29;BYSETPOS=-1")
        self.assertEqual(C.rrule(event(date="2026-01-31", repeat="month")), "FREQ=MONTHLY;BYMONTHDAY=28,29,30,31;BYSETPOS=-1")
        self.assertEqual(C.rrule(event(date="2026-01-15", repeat="month")), "FREQ=MONTHLY")
        self.assertIsNone(C.rrule(event(repeat="none")))

    def test_text_is_escaped_and_cannot_add_properties(self):
        lines = C.ics(event(kind="reminder", title="a;b,c\\d\nATTACH:http://x"))
        summary = [l for l in lines if l.startswith("SUMMARY:")][0]
        self.assertEqual(summary, "SUMMARY:a\\;b\\,c\\\\d ATTACH:http://x")
        self.assertFalse(any(l.startswith("ATTACH") for l in lines))

    def test_folding_keeps_utf8_whole(self):
        line = "SUMMARY:" + "é" * 100
        folded = C.fold(line)
        for part in folded.split("\r\n"):
            self.assertLessEqual(len(part.encode("utf-8")), 75)
        self.assertEqual(folded.replace("\r\n ", ""), line)

    def test_body_has_dtstamp_and_crlf(self):
        body = C.ics_body(C.ics(event())).decode("utf-8")
        self.assertTrue(body.endswith("\r\n"))
        self.assertIn("\r\nDTSTAMP:", body)

    def test_invalid_entries_are_skipped(self):
        self.assertEqual(C.events_of([{"title": "x", "kind": "party", "date": "2026-01-01", "repeat": "none"},
                                      "junk", {"title": "x", "kind": "meeting", "date": "2026-02-30", "repeat": "none"}]), [])

    def test_only_https_except_localhost(self):
        self.assertTrue(C.url_allowed("https://caldav.icloud.com/"))
        self.assertTrue(C.url_allowed("http://127.0.0.1:5232/"))
        self.assertFalse(C.url_allowed("http://caldav.example.com/"))
        self.assertFalse(C.url_allowed("file:///etc/passwd"))

    def test_password_only_goes_to_trusted_origins(self):
        self.assertEqual(C.origin_of("https://Dav.Example.org/x"), "https://dav.example.org:443")
        self.assertEqual(C.origin_of("http://127.0.0.1:5232/"), "http://127.0.0.1:5232")
        custom = {"https://dav.example.org:443"}
        self.assertTrue(C.origin_trusted("https://dav.example.org/cal/", custom, False))
        self.assertTrue(C.origin_trusted("https://dav.example.org:443/cal/", custom, False))
        for bad in ("https://dav.example.org:8443/", "https://evil.dav.example.org/", "https://example.org/",
                    "http://dav.example.org/", "https://caldav.icloud.com/"):
            self.assertFalse(C.origin_trusted(bad, custom, False), bad)

    def test_icloud_trusts_only_apples_caldav_hosts_on_443(self):
        for good in ("https://caldav.icloud.com/", "https://p42-caldav.icloud.com:443/1/calendars/"):
            self.assertTrue(C.origin_trusted(good, set(), True), good)
        for bad in ("https://p42-caldav.icloud.com:8443/", "http://p42-caldav.icloud.com/",
                    "https://www.icloud.com/", "https://evil.p42-caldav.icloud.com/",
                    "https://caldav.icloud.com.evil.example/", "https://evil-icloud.com/"):
            self.assertFalse(C.origin_trusted(bad, set(), True), bad)

    def test_request_refuses_untrusted_origins_before_sending(self):
        C.TRUSTED_ORIGINS, C.TRUST_ICLOUD = {"https://dav.example.org:443"}, False
        for url in ("https://dav.example.org:8443/", "https://sub.dav.example.org/"):
            with self.assertRaises(C.DavError) as e:
                C.request("PROPFIND", url, "u", "p")
            self.assertEqual(e.exception.kind, "untrusted")


if __name__ == "__main__":
    unittest.main()
