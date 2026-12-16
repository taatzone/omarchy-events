# Events

An Omarchy bar widget for birthdays, anniversaries, meetings and reminders, synced to iCloud Calendar (your iPhone, iPad and Mac), Google Calendar, or any other CalDAV calendar (Fastmail, Nextcloud…).

![Events panel](preview.png)

- The bar shows a calendar icon. When an event is today or tomorrow, it shows that event's name too, in the alert color on the day.
- Click it for every event, soonest first ("Today", "Tomorrow at 9:30 AM", "In 12 days"), with ages for birthdays ("Turns 36") and years for anniversaries, plus a form to add one.
- Events can repeat yearly, monthly or weekly. A monthly event on the 31st falls on the last day of shorter months, and a 29 February birthday on the 28th in other years, both in the bar and in your calendar.
- Once a calendar is connected, every event becomes a native calendar event with an alarm: birthdays, anniversaries and other all-day events at 09:00 that day, meetings 15 minutes before, and timed reminders on the dot. Your phone sends the alerts. (Google can't alert later than midnight on the day of an all-day event, so there they come at 09:00 the day before.)

## Add an event

Type what it is (a name for a birthday), pick Birthday, Anniversary, Meeting or Reminder, and give the date as `YYYY-MM-DD`. If you don't know the birth year, write just `MM-DD`. Add a time as `HH:MM` for a meeting, or leave it empty for an all-day event. Picking a kind sets a sensible repeat (yearly for birthdays and anniversaries, once for the rest), which you can change. Press Enter or Add. Tab moves between fields, and the × on a row deletes it, from the calendar too.

## Connect your calendar

Click **Connect calendar** in the panel. A terminal opens and asks which calendar to use: iCloud, Google Calendar, or another CalDAV server. You can also run it yourself:

```bash
python3 ~/.config/omarchy/plugins/io.github.taatzone.events/bin/omarchy-events-caldav setup
```

### iCloud

1. Enter your Apple Account email and an **app-specific password**. Make one at [account.apple.com](https://account.apple.com) → Sign-In and Security → App-Specific Passwords. Your real Apple Account password won't work, and isn't needed.
2. Pick a calendar. The default creates a new calendar called **Events**, which shows up on all your Apple devices.

The password goes into your desktop keyring (GNOME Keyring, through `secret-tool`) and never into a file. The account and calendar address are saved in `~/.config/omarchy-events/caldav.json`.

### Google Calendar

Google only lets apps in through "Sign in with Google", and every app that does so needs an OAuth client. You make your own, free, once, in about five minutes:

1. Go to [console.cloud.google.com](https://console.cloud.google.com), create a project (any name), and under **APIs & Services → Library** enable the **Google Calendar API**.
2. Under **APIs & Services → OAuth consent screen** (Google Auth Platform), choose **External**, fill in an app name and your email, and add your own Google account as a **test user**. Then, under **Audience**, click **Publish app**. Without that, Google signs you out after 7 days. You don't need Google's verification for an app only you use.
3. Under **Credentials → Create credentials → OAuth client ID**, pick **Desktop app**. Copy the **client ID** and **client secret**.
4. Run setup, choose Google Calendar, and paste them in. Your browser opens Google's sign-in. Because the app is your own and unverified, Google shows a warning: click **Advanced → Go to (your app)**, then allow access.

The plugin asks Google only for the `calendar.app.created` permission. It makes its own **Events** calendar and can manage events there, but it can't see or change any of your other calendars. The sign-in (a refresh token) and the client secret go into your desktop keyring, never into a file. Disconnecting also tells Google to revoke the sign-in.

### How sync works

- It's **one way**: the bar's list is the source of truth. Adding or deleting an event here adds or deletes it in the calendar. Events you make on your phone stay in the calendar and aren't pulled into the bar, and events this widget didn't create are never touched.
- An event is uploaded only when it is new or has changed, so an ordinary refresh doesn't go online at all. Hand edits to the events file and changes from other monitors' bars are synced the same way.
- If the network is down, it says so in the panel and tries again every five minutes until it gets through. **Sync now** retries straight away.
- For Google, only Google's own API hosts are called (`oauth2.googleapis.com` and `www.googleapis.com`, HTTPS on port 443), and redirects are never followed. Timed events carry your time zone, so a weekly 09:30 meeting stays at 09:30 across daylight-saving changes.
- For iCloud and CalDAV, the password is only sent over HTTPS, and only to the exact address you connected (scheme, host and port). If a custom server redirects to another address, even another port or subdomain of the same host, setup asks before sending anything there, and sync refuses any address you didn't approve. For iCloud it goes only to Apple's CalDAV hosts (`caldav.icloud.com` and the `pNN-caldav.icloud.com` hosts accounts live on) on port 443. Requests have 20-second timeouts and a 5 MB limit on each answer. Calendar times are "floating", so a 09:30 meeting stays at 09:30 local time wherever you read it.

To disconnect, which forgets the password or sign-in and the settings but leaves the events in the calendar:

```bash
python3 ~/.config/omarchy/plugins/io.github.taatzone.events/bin/omarchy-events-caldav disconnect
```

## Install

```bash
omarchy plugin add https://github.com/taatzone/omarchy-events --enable
```

It needs `python3` and `secret-tool` (from `libsecret`), and Omarchy ships both.

Bind a key to open it:

```
omarchy-shell io.github.taatzone.events toggle
```

## Where it's kept

`$XDG_DATA_HOME/omarchy-events/events.json` (by default `~/.local/share/omarchy-events/events.json`), a JSON list you can edit by hand:

```json
[
  { "id": "a1", "title": "Sam", "kind": "birthday", "date": "1990-03-14", "time": "", "repeat": "year" },
  { "id": "a2", "title": "Team standup", "kind": "meeting", "date": "2026-12-16", "time": "09:30", "repeat": "week", "minutes": 30 }
]
```

`kind` is `birthday`, `anniversary`, `meeting` or `reminder`. `repeat` is `none`, `year`, `month` or `week`. `time` is `HH:MM`, or empty for all day. A birthday with an unknown year is kept in the year 1604, as Apple Calendar does. `minutes`, the length of a timed event, is optional and defaults to 60.

The file is read and written the same way as in [Subscriptions](https://github.com/taatzone/omarchy-subscriptions). Every bar on every monitor shares it, one change at a time, re-reading it before each change. A file that isn't a valid list, is larger than 1 MB, or isn't a regular file is never overwritten. It keeps up to 200 events and never deletes one to make room.

## Tests

```bash
node tests/model.test.js
python3 -I tests/test_caldav.py
python3 -I tests/test_google.py   # against a fake Google on localhost
```

## Remove

```bash
omarchy plugin remove io.github.taatzone.events
```

Your events stay in `~/.local/share/omarchy-events/`, and in your calendar, until you delete them.

## License

MIT
