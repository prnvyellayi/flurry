#!/usr/bin/env python3
"""Flurry leaderboard service.

Stores what people who opted in chose to share: a handle and, per day and mode, a few typing
aggregates. There is no manager or admin role, no endpoint returns another person's daily rows,
and no email is ever asked for or stored.

    python3 server/flurry_boards.py --db boards.sqlite --port 8787
    python3 server/flurry_boards.py --db mongodb+srv://... --port 8787

The boards live in a SQLite file (Python standard library only) or, when the address starts with
`mongodb`, in MongoDB (needs `pymongo`). `server/api/index.py` runs the same service on Vercel.
The service speaks plain HTTP; in front of the internet it belongs behind something that
terminates TLS.

Only the global board can be read without signing in: its ranked list at `/v1/public/global`
(handles and figures) and its week's statistics at `/v1/public/stats` (anonymous totals and, for
members who are not hidden, award winners by handle with the winning figure), as the web pages
show them. Every other board is for its members alone.

People sign in with GitHub or Google (`/v1/auth/...`). The service asks those for nothing but
proof of who is signing in, and keeps one thing from the answer: the account's number there, so
the same person gets the same handle back on a new Mac. No email or name is kept. The account's
public profile picture is shown beside the handle on the board, passed on from the provider through
`/v1/public/avatar/<handle>`; `PUT /v1/me {"picture": false}` switches it off.
"""

import argparse
import datetime
import base64
import hashlib
import html
import hmac
import json
import math
import re
import secrets
import os
import sqlite3
import time
import traceback
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import urllib.error
import urllib.request
from urllib.parse import parse_qs, urlencode, urlsplit

NOTICE = "Boards are for fun, not prizes."
MODES = ("prose", "coding", "terminal", "chat", "prompting", "browser", "other")
# Personal chat is no part of the board: people write there in any language and spelling they
# like, and speed is counted in dictionary words. A client that still sends it is not refused;
# the mode is left out when a day is taken in, and out of days stored before this rule.
OFF_BOARD_MODES = frozenset({"chat"})
RANKED_MODES = tuple(m for m in MODES if m not in OFF_BOARD_MODES)
# The voice board's own measures: minutes spoken, how many dictations, the seconds an average one
# lasted, the days with one, and an estimate of the minutes saved against the person's own typing.
VOICE_METRICS = ("voice", "voice_count", "voice_avg", "voice_days", "voice_saved",
                 "voice_faster", "voice_speed", "voice_fix", "voice_share")
# Ranked lowest first: fewer corrections for each 100 words dictated is better.
LOWER_IS_BETTER = ("voice_fix",)
METRICS = ("speed", "accuracy", "consistency") + VOICE_METRICS
# The estimate reckons speech at this many words a minute: nobody's words are ever seen.
SPOKEN_WPM = 150
# What the website counts about its own use: the pages, the shape of an event's name, and how many
# different ones a day may hold.
HIT_PAGES = ("/", "/board", "/stats", "/guide", "/privacy", "/help/permission")
HIT_EVENT = re.compile(r"view|visit|click:[a-z0-9_.:/#-]{1,60}")
MAX_HIT_KINDS_PER_DAY = 600
# How long a board's worked-out rankings are kept in memory, how many boards' worth, and how many
# days one request may carry.
SNAPSHOT_SECONDS, MAX_SNAPSHOTS, MAX_DAYS_PER_REQUEST = 120, 64, 31
# Each of the fifty rankings in that answer carries this many rows: the app shows the top of a
# board and the caller's own place, and a hundred rows fifty times over is 400 KB an hour a Mac.
RANKS_ROWS = 25
# A board this small is worked out again as soon as one of its people sends a day; a bigger one
# waits out its two minutes, or every sync by anyone would throw the work away.
SMALL_BOARD = 200
# The typing speed that estimate compares with is taken over this many days ending with the
# period's last: a day's or a week's typing is too little to judge a person's speed by.
TYPING_SPEED_DAYS = 30
# Dictation, as a day reports it: how many times a dictation app typed for the person, and the
# seconds its microphone was on for them. Ranked by minutes spoken; it has no modes.
VOICE_KEYS = {"dictations", "seconds"}
# Sent as well by a Mac that counts dictated words and the corrections after a dictation.
VOICE_OPTIONAL = {"words", "counted_seconds", "fixes"}
MAX_VOICE_DICTATIONS, MAX_VOICE_SECONDS = 5000, 16 * 3600
# Nobody speaks faster than this for long: more words than it allows for the time is refused.
MAX_SPOKEN_WPM = 400
GLOBAL_BOARD = "global"

# Room for a fortnight of days in one request; a single day is about a kilobyte.
MAX_BODY_BYTES = 48 * 1024
MAX_CLOCK_SKEW_SECONDS = 300
# Active minutes a member needs in the period (a day, a week, a month or all time) to be ranked.
MIN_ACTIVE_MINUTES = 1
# The same, in words: "1 active minute", "5 active minutes".
MIN_ACTIVE_TEXT = f"{MIN_ACTIVE_MINUTES} active minute" + ("" if MIN_ACTIVE_MINUTES == 1 else "s")
# A board answer lists at most this many rows; the caller's own figure is always in `you`.
MAX_ROWS = 100
# A day is unranked above this net speed, or when the rhythm figure (the coefficient of variation
# of the gaps between keys) is this even over a long stretch, as a macro's is.
MAX_PLAUSIBLE_NET_WPM = 220
MIN_HUMAN_RHYTHM = 0.05
RHYTHM_CHECK_MINUTES = 30

HANDLE = re.compile(r"[A-Za-z0-9_-]{3,24}")
DAY = re.compile(r"\d{4}-\d{2}-\d{2}")
WEEK = re.compile(r"(\d{4})-W(\d{2})")
MONTH = re.compile(r"(\d{4})-(\d{2})")
# Letters that are hard to tell apart (0/o, 1/l/i) are left out of board codes.
CODE_ALPHABET = "abcdefghjkmnpqrstuvwxyz23456789"
CODE_LENGTH = 8
# An organisation's name is shown to everyone who signs in, so it is kept to plain characters.
ORG_NAME = re.compile(r"[A-Za-z0-9][A-Za-z0-9 &.'-]{1,31}")
MAX_ORGS = 200
# How many organisations one person can be in, counting those they have asked to join.
MAX_OWN_ORGS = 5
ORG_ACTIONS = ("allow", "remove", "admin", "unadmin", "add")
MAX_ORG_HANDLES = 500
# A sign-in has this long from the app asking for it to the person finishing it in the browser.
SESSION_SECONDS = 600
# Signed in on the website: how long the cookie lasts, and the two cookies' names. `flurry_signin`
# ties the trip to GitHub or Google to the browser that started it; `flurry_web` is the sign-in.
WEB_SESSION_SECONDS = 30 * 24 * 3600
WEB_COOKIE, SIGNIN_COOKIE = "flurry_web", "flurry_signin"
# For a sign-in begun at another of the site's addresses: the secret kept in that browser while the
# trip to GitHub or Google is made from the main address, and how long the code that carries the
# sign-in back is good for.
HANDOFF_COOKIE, HANDOFF_SECONDS = "flurry_handoff", 60
SIGNIN_CODE_LENGTH = 4
MODE_KEYS = {"net_wpm", "accuracy", "active_minutes", "clean_words", "median_burst_wpm", "burst_count", "rhythm"}

SCHEMA = """
CREATE TABLE IF NOT EXISTS installs(
    id TEXT PRIMARY KEY, handle TEXT NOT NULL, handle_key TEXT NOT NULL UNIQUE,
    secret TEXT NOT NULL, hidden INTEGER NOT NULL DEFAULT 0, account TEXT,
    picture TEXT, picture_off INTEGER NOT NULL DEFAULT 0, created TEXT);
CREATE TABLE IF NOT EXISTS sessions(
    id TEXT PRIMARY KEY, token TEXT NOT NULL, provider TEXT NOT NULL, code TEXT NOT NULL,
    status TEXT NOT NULL, account TEXT, confirm TEXT, created REAL NOT NULL, picture TEXT);
CREATE TABLE IF NOT EXISTS boards(code TEXT PRIMARY KEY, name TEXT NOT NULL);
CREATE TABLE IF NOT EXISTS web_sessions(id TEXT PRIMARY KEY, install TEXT NOT NULL, created REAL NOT NULL);
CREATE TABLE IF NOT EXISTS hits(day TEXT NOT NULL, page TEXT NOT NULL, event TEXT NOT NULL, n INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY(day, page, event)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS memberships(
    board TEXT NOT NULL, install TEXT NOT NULL, PRIMARY KEY(board, install)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS days(
    install TEXT NOT NULL, day TEXT NOT NULL, goal_met INTEGER NOT NULL,
    unranked INTEGER NOT NULL, reason TEXT,
    PRIMARY KEY(install, day)) WITHOUT ROWID;
CREATE TABLE IF NOT EXISTS day_modes(
    install TEXT NOT NULL, day TEXT NOT NULL, mode TEXT NOT NULL,
    net_wpm REAL, accuracy REAL, active_minutes REAL NOT NULL, clean_words INTEGER NOT NULL,
    median_burst_wpm REAL, burst_count INTEGER NOT NULL, rhythm REAL,
    PRIMARY KEY(install, day, mode)) WITHOUT ROWID;
"""
SESSION_FIELDS = ("id", "token", "provider", "code", "status", "account", "confirm", "created", "picture")
MODE_COLUMNS = ("net_wpm", "accuracy", "active_minutes", "clean_words", "median_burst_wpm", "burst_count", "rhythm")


class ApiError(Exception):
    def __init__(self, status, message):
        super().__init__(message)
        self.status = status
        self.message = message


# ---------------------------------------------------------------------------------------------
# Storage. Both stores answer the same questions in the same shapes; the service above them does
# not know which one it has. An install is {id, handle, secret, hidden}, a board {code, name}, a
# day {day, goal_met, unranked, modes: {mode: {the seven figures}}}.


class SqliteStore:
    """One connection, opened for one request and wrapped in one transaction."""

    def __init__(self, path):
        db = sqlite3.connect(path, timeout=10, isolation_level=None)
        db.row_factory = sqlite3.Row
        db.execute("PRAGMA journal_mode=WAL")
        db.execute("PRAGMA secure_delete=ON")
        db.executescript(SCHEMA)
        # A file made before sign-in existed has no account column.
        if "account" not in {row["name"] for row in db.execute("PRAGMA table_info(installs)")}:
            db.execute("ALTER TABLE installs ADD COLUMN account TEXT")
        # Nor, before profile pictures, the columns for them.
        columns = {row["name"] for row in db.execute("PRAGMA table_info(installs)")}
        if "picture" not in columns:
            db.execute("ALTER TABLE installs ADD COLUMN picture TEXT")
        if "picture_off" not in columns:
            db.execute("ALTER TABLE installs ADD COLUMN picture_off INTEGER NOT NULL DEFAULT 0")
        if "picture" not in {row["name"] for row in db.execute("PRAGMA table_info(sessions)")}:
            db.execute("ALTER TABLE sessions ADD COLUMN picture TEXT")
        # Nor, before sign-ups were counted, the day each person signed up.
        if "created" not in columns:
            db.execute("ALTER TABLE installs ADD COLUMN created TEXT")
        # Nor, before organisations, the mark that makes a board one.
        if "org_key" not in {row["name"] for row in db.execute("PRAGMA table_info(boards)")}:
            db.execute("ALTER TABLE boards ADD COLUMN org_key TEXT")
        # Nor, before dictation was counted, a day's dictations.
        if "voice_n" not in {row["name"] for row in db.execute("PRAGMA table_info(days)")}:
            db.execute("ALTER TABLE days ADD COLUMN voice_n INTEGER NOT NULL DEFAULT 0")
            db.execute("ALTER TABLE days ADD COLUMN voice_s REAL NOT NULL DEFAULT 0")
        # Nor, before words were counted, the words, the time they cover and the corrections.
        if "voice_w" not in {row["name"] for row in db.execute("PRAGMA table_info(days)")}:
            db.execute("ALTER TABLE days ADD COLUMN voice_w INTEGER NOT NULL DEFAULT 0")
            db.execute("ALTER TABLE days ADD COLUMN voice_cs REAL NOT NULL DEFAULT 0")
            db.execute("ALTER TABLE days ADD COLUMN voice_f INTEGER NOT NULL DEFAULT 0")
        # A membership's role: NULL for an ordinary member, `admin`, or `pending` while an admin has not let the person in.
        if "role" not in {row["name"] for row in db.execute("PRAGMA table_info(memberships)")}:
            db.execute("ALTER TABLE memberships ADD COLUMN role TEXT")
        db.execute("CREATE UNIQUE INDEX IF NOT EXISTS boards_org ON boards(org_key) WHERE org_key IS NOT NULL")
        db.execute("CREATE UNIQUE INDEX IF NOT EXISTS installs_account ON installs(account) WHERE account IS NOT NULL")
        db.execute("INSERT OR IGNORE INTO boards(code, name) VALUES(?, ?)", (GLOBAL_BOARD, "Global"))
        self.db = db

    def begin(self):
        self.db.execute("BEGIN IMMEDIATE")

    def commit(self):
        self.db.execute("COMMIT")

    def rollback(self):
        self.db.execute("ROLLBACK")

    def close(self):
        self.db.close()

    def one(self, sql, values=()):
        return self.db.execute(sql, values).fetchone()

    # -- installs

    @staticmethod
    def as_install(row):
        return row and {
            "id": row["id"], "handle": row["handle"], "secret": row["secret"], "hidden": bool(row["hidden"]),
            "account": row["account"], "picture": row["picture"], "picture_off": bool(row["picture_off"]),
        }

    def install(self, install_id):
        return self.as_install(self.one("SELECT * FROM installs WHERE id = ?", (install_id,)))

    def install_of_handle(self, handle):
        return self.as_install(self.one("SELECT * FROM installs WHERE handle_key = ?", (handle.lower(),)))

    def handles(self):
        return [r["handle"] for r in self.db.execute("SELECT handle FROM installs")]

    def install_of_account(self, account):
        return self.as_install(self.one("SELECT * FROM installs WHERE account = ?", (account,)))

    def handle_taken(self, handle):
        return self.one("SELECT 1 FROM installs WHERE handle_key = ?", (handle.lower(),)) is not None

    def add_install(self, install_id, handle, secret, account=None, created=None):
        """False when the handle, whatever its case, is taken, or the account already has one.
        `created` is the day of signing up, kept to count sign-ups by day."""
        if self.handle_taken(handle) or (account is not None and self.install_of_account(account)):
            return False
        self.db.execute(
            "INSERT INTO installs(id, handle, handle_key, secret, account, created) VALUES(?,?,?,?,?,?)",
            (install_id, handle, handle.lower(), secret, account, created),
        )
        return True

    def signups(self):
        """One entry per person: the day they signed up, and whether that is a guess. Before the
        day was kept, the first day they sent stands in for it; with neither, the day is None."""
        rows = self.db.execute(
            "SELECT i.created AS created, (SELECT MIN(day) FROM days d WHERE d.install = i.id) AS first FROM installs i")
        return [{"day": r["created"] or r["first"], "guessed": r["created"] is None} for r in rows]

    def set_secret(self, install_id, secret):
        self.db.execute("UPDATE installs SET secret = ? WHERE id = ?", (secret, install_id))

    # -- sign-ins in progress

    def add_session(self, session):
        self.db.execute(
            "INSERT INTO sessions(id, token, provider, code, status, account, confirm, created, picture) VALUES(?,?,?,?,?,?,?,?,?)",
            tuple(session.get(key) for key in SESSION_FIELDS),
        )

    def session(self, session_id):
        row = self.one("SELECT * FROM sessions WHERE id = ?", (session_id,))
        return row and {key: row[key] for key in SESSION_FIELDS}

    def update_session(self, session_id, **fields):
        for key, value in fields.items():
            assert key in SESSION_FIELDS
            self.db.execute(f"UPDATE sessions SET {key} = ? WHERE id = ?", (value, session_id))

    def remove_session(self, session_id):
        self.db.execute("DELETE FROM sessions WHERE id = ?", (session_id,))

    def purge_sessions(self, before):
        self.db.execute("DELETE FROM sessions WHERE created < ?", (before,))

    # -- what is pressed on the website: a count for each day, page and thing. Nothing about who.

    def add_hit(self, day, page, event, most):
        """One more for that day, page and event. A day takes `most` different ones and then only
        counts those it already has, so nobody can fill the table with made-up names."""
        if not self.one("SELECT 1 FROM hits WHERE day = ? AND page = ? AND event = ?", (day, page, event)):
            if self.one("SELECT COUNT(*) FROM hits WHERE day = ?", (day,))[0] >= most:
                return
        self.db.execute(
            "INSERT INTO hits(day, page, event, n) VALUES(?,?,?,1) ON CONFLICT(day, page, event) DO UPDATE SET n = n + 1",
            (day, page, event))

    def hits(self, since_day):
        rows = self.db.execute("SELECT day, page, event, n FROM hits WHERE day >= ? ORDER BY day, page, event", (since_day,))
        return [{"day": r["day"], "page": r["page"], "event": r["event"], "n": r["n"]} for r in rows]

    # -- people signed in on the website. `key` is the hash of the cookie, never the cookie itself.

    def add_web_session(self, key, install_id, created):
        self.db.execute("INSERT INTO web_sessions(id, install, created) VALUES(?, ?, ?)", (key, install_id, created))

    def web_session(self, key):
        row = self.one("SELECT install, created FROM web_sessions WHERE id = ?", (key,))
        return row and {"install": row["install"], "created": row["created"]}

    def remove_web_session(self, key):
        self.db.execute("DELETE FROM web_sessions WHERE id = ?", (key,))

    def purge_web_sessions(self, before=None, install_id=None):
        if before is not None:
            self.db.execute("DELETE FROM web_sessions WHERE created < ?", (before,))
        if install_id is not None:
            self.db.execute("DELETE FROM web_sessions WHERE install = ?", (install_id,))

    def set_hidden(self, install_id, hidden):
        self.db.execute("UPDATE installs SET hidden = ? WHERE id = ?", (int(hidden), install_id))

    def set_picture(self, install_id, picture):
        self.db.execute("UPDATE installs SET picture = ? WHERE id = ?", (picture, install_id))

    def set_picture_off(self, install_id, off):
        self.db.execute("UPDATE installs SET picture_off = ? WHERE id = ?", (int(off), install_id))

    def remove_install(self, install_id):
        self.db.execute("DELETE FROM installs WHERE id = ?", (install_id,))

    # -- boards and who is on them

    def board(self, code):
        row = self.one("SELECT * FROM boards WHERE code = ?", (code,))
        return row and {"code": row["code"], "name": row["name"], "org": row["org_key"] is not None}

    def add_board(self, code, name, org_key=None):
        """False when the code is already a board. An organisation carries `org_key`, its name
        folded for comparing; a second one with the same key raises ApiError 409."""
        if self.one("SELECT 1 FROM boards WHERE code = ?", (code,)):
            return False
        if org_key is not None and self.one("SELECT 1 FROM boards WHERE org_key = ?", (org_key,)):
            raise ApiError(409, "an organisation with that name already exists: join it instead")
        self.db.execute("INSERT INTO boards(code, name, org_key) VALUES(?, ?, ?)", (code, name, org_key))
        return True

    def orgs(self):
        rows = self.db.execute(
            "SELECT b.code, b.name, COUNT(m.install) AS members FROM boards b"
            " LEFT JOIN memberships m ON m.board = b.code AND (m.role IS NULL OR m.role != 'pending')"
            " WHERE b.org_key IS NOT NULL GROUP BY b.code")
        return [{"code": r["code"], "name": r["name"], "members": r["members"]} for r in rows]

    def remove_board(self, code):
        self.db.execute("DELETE FROM boards WHERE code = ?", (code,))

    def boards_of(self, install_id):
        rows = self.db.execute(
            "SELECT b.code, b.name, b.org_key, m.role FROM memberships m JOIN boards b ON b.code = m.board WHERE m.install = ? ORDER BY b.code",
            (install_id,),
        )
        return [{"code": r["code"], "name": r["name"], "org": r["org_key"] is not None, "role": r["role"] or "member"} for r in rows]

    def add_member(self, code, install_id, role=None):
        """Someone already on the board keeps the role they have."""
        self.db.execute("INSERT OR IGNORE INTO memberships(board, install, role) VALUES(?, ?, ?)", (code, install_id, role))

    def set_role(self, code, install_id, role):
        self.db.execute("UPDATE memberships SET role = ? WHERE board = ? AND install = ?", (role, code, install_id))

    def role(self, code, install_id):
        """`member`, `admin` or `pending`; None for someone not on the board."""
        row = self.one("SELECT role FROM memberships WHERE board = ? AND install = ?", (code, install_id))
        return row and (row["role"] or "member")

    def roster(self, code):
        """Everyone on the board with their role, those waiting to be let in included."""
        rows = self.db.execute(
            "SELECT i.id, i.handle, m.role FROM memberships m JOIN installs i ON i.id = m.install WHERE m.board = ?", (code,))
        return [{"id": r["id"], "handle": r["handle"], "role": r["role"] or "member"} for r in rows]

    def remove_member(self, code, install_id):
        self.db.execute("DELETE FROM memberships WHERE board = ? AND install = ?", (code, install_id))

    def remove_memberships(self, install_id):
        self.db.execute("DELETE FROM memberships WHERE install = ?", (install_id,))

    def is_member(self, code, install_id):
        return self.one("SELECT 1 FROM memberships WHERE board = ? AND install = ?", (code, install_id)) is not None

    def board_has_members(self, code):
        return self.one("SELECT 1 FROM memberships WHERE board = ?", (code,)) is not None

    def on_any_board(self, install_id):
        return self.one("SELECT 1 FROM memberships WHERE install = ?", (install_id,)) is not None

    def members(self, code):
        rows = self.db.execute(
            "SELECT i.id, i.handle, i.hidden, i.account, i.picture, i.picture_off"
            " FROM memberships m JOIN installs i ON i.id = m.install WHERE m.board = ? AND (m.role IS NULL OR m.role != 'pending')",
            (code,),
        )
        return [{"id": r["id"], "handle": r["handle"], "hidden": bool(r["hidden"]),
                 "account": r["account"], "picture": r["picture"], "picture_off": bool(r["picture_off"])} for r in rows]

    # -- days

    def board_days(self, code, first_day, last_day):
        """Every member's days in the period (all of them when `first_day` is None), by install."""
        where, values = "install IN (SELECT install FROM memberships WHERE board = ?)", [code]
        if first_day is not None:
            where += " AND day BETWEEN ? AND ?"
            values += [first_day, last_day]
        days = {}
        for r in self.db.execute(f"SELECT install, day, goal_met, unranked, voice_n, voice_s, voice_w, voice_cs, voice_f FROM days WHERE {where}", values):
            days[(r["install"], r["day"])] = {
                "day": r["day"], "goal_met": bool(r["goal_met"]), "unranked": bool(r["unranked"]), "modes": {},
                "voice": {"dictations": r["voice_n"], "seconds": r["voice_s"], "words": r["voice_w"],
                          "counted_seconds": r["voice_cs"], "fixes": r["voice_f"]},
            }
        for r in self.db.execute(f"SELECT * FROM day_modes WHERE {where}", values):
            day = days.get((r["install"], r["day"]))
            if day is not None and r["mode"] not in OFF_BOARD_MODES:
                day["modes"][r["mode"]] = {key: r[key] for key in MODE_COLUMNS}
        by_install = {}
        for (install_id, _), day in days.items():
            by_install.setdefault(install_id, []).append(day)
        return by_install

    def put_day(self, install_id, day, goal_met, reason, modes, voice=None):
        self.db.execute("DELETE FROM day_modes WHERE install = ? AND day = ?", (install_id, day))
        voice = voice or {"dictations": 0, "seconds": 0}
        self.db.execute(
            "INSERT OR REPLACE INTO days(install, day, goal_met, unranked, reason, voice_n, voice_s, voice_w, voice_cs, voice_f)"
            " VALUES(?,?,?,?,?,?,?,?,?,?)",
            (install_id, day, int(goal_met), int(reason is not None), reason, voice["dictations"], voice["seconds"],
             voice.get("words", 0), voice.get("counted_seconds", 0), voice.get("fixes", 0)),
        )
        for mode, m in modes.items():
            self.db.execute(
                "INSERT INTO day_modes(install, day, mode, net_wpm, accuracy, active_minutes, clean_words,"
                " median_burst_wpm, burst_count, rhythm) VALUES(?,?,?,?,?,?,?,?,?,?)",
                (install_id, day, mode) + tuple(m[key] for key in MODE_COLUMNS),
            )

    def delete_days(self, install_id):
        self.db.execute("DELETE FROM day_modes WHERE install = ?", (install_id,))
        self.db.execute("DELETE FROM days WHERE install = ?", (install_id,))

    def count(self, what):
        """How many installs, boards, memberships, days or day_modes are stored. For tests."""
        return self.one(f"SELECT COUNT(*) FROM {what}")[0]


class MongoStore:
    """The same boards in MongoDB. One store, and so one connection pool, serves every request.

    A request's writes are not one transaction here. Each write is safe to repeat and the unique
    keys hold on their own (a handle, a board code, one membership per person and board, one
    document per person and day), so a request cut off half way leaves nothing a retry does not
    put right."""

    def __init__(self, uri, database=None):
        import pymongo  # Only this store needs it; the SQLite service stays standard library only.
        from pymongo.errors import DuplicateKeyError

        self.duplicate = DuplicateKeyError
        self.client = pymongo.MongoClient(uri, serverSelectionTimeoutMS=8000, appname="flurry-boards")
        db = self.client[database or os.environ.get("FLURRY_MONGO_DB", "flurry_boards")]
        self.installs, self.boards = db["installs"], db["boards"]
        self.memberships, self.days = db["memberships"], db["days"]
        self.sessions = db["sessions"]
        self.web_sessions = db["web_sessions"]
        self.hit_counts = db["hits"]
        self.hit_counts.create_index("day")
        self.installs.create_index("handle_key", unique=True)
        self.installs.create_index("account", unique=True, partialFilterExpression={"account": {"$type": "string"}})
        self.memberships.create_index([("board", 1), ("install", 1)], unique=True)
        self.memberships.create_index("install")
        self.days.create_index([("install", 1), ("day", 1)], unique=True)
        self.boards.create_index("org_key", unique=True, partialFilterExpression={"org_key": {"$type": "string"}})
        self.boards.update_one({"_id": GLOBAL_BOARD}, {"$setOnInsert": {"name": "Global"}}, upsert=True)

    def begin(self):
        pass

    commit = rollback = close = begin

    # -- installs

    @staticmethod
    def as_install(doc):
        return doc and {
            "id": doc["_id"], "handle": doc["handle"], "secret": doc["secret"], "hidden": bool(doc["hidden"]),
            "account": doc.get("account"), "picture": doc.get("picture"), "picture_off": bool(doc.get("picture_off")),
        }

    def install(self, install_id):
        return self.as_install(self.installs.find_one({"_id": install_id}))

    def install_of_handle(self, handle):
        return self.as_install(self.installs.find_one({"handle_key": handle.lower()}))

    def handles(self):
        return [d["handle"] for d in self.installs.find({}, {"handle": 1})]

    def install_of_account(self, account):
        return self.as_install(self.installs.find_one({"account": account}))

    def handle_taken(self, handle):
        return self.installs.find_one({"handle_key": handle.lower()}, {"_id": 1}) is not None

    def add_install(self, install_id, handle, secret, account=None, created=None):
        doc = {"_id": install_id, "handle": handle, "handle_key": handle.lower(), "secret": secret, "hidden": False}
        if account is not None:
            doc["account"] = account
        if created is not None:
            doc["created"] = created
        try:
            self.installs.insert_one(doc)
        except self.duplicate:
            return False
        return True

    def signups(self):
        first = {}
        for d in self.days.find({}, {"install": 1, "day": 1}):
            if d["install"] not in first or d["day"] < first[d["install"]]:
                first[d["install"]] = d["day"]
        return [{"day": i.get("created") or first.get(i["_id"]), "guessed": not i.get("created")}
                for i in self.installs.find({}, {"created": 1})]

    def set_secret(self, install_id, secret):
        self.installs.update_one({"_id": install_id}, {"$set": {"secret": secret}})

    # -- sign-ins in progress

    def add_session(self, session):
        self.sessions.insert_one({("_id" if key == "id" else key): session.get(key) for key in SESSION_FIELDS})

    def session(self, session_id):
        doc = self.sessions.find_one({"_id": session_id})
        return doc and {key: doc.get("_id" if key == "id" else key) for key in SESSION_FIELDS}

    def update_session(self, session_id, **fields):
        self.sessions.update_one({"_id": session_id}, {"$set": fields})

    def remove_session(self, session_id):
        self.sessions.delete_one({"_id": session_id})

    def purge_sessions(self, before):
        self.sessions.delete_many({"created": {"$lt": before}})

    def add_hit(self, day, page, event, most):
        key = f"{day} {page} {event}"
        if self.hit_counts.find_one({"_id": key}, {"_id": 1}) is None and self.hit_counts.count_documents({"day": day}) >= most:
            return
        self.hit_counts.update_one({"_id": key}, {"$inc": {"n": 1}, "$setOnInsert": {"day": day, "page": page, "event": event}}, upsert=True)

    def hits(self, since_day):
        found = self.hit_counts.find({"day": {"$gte": since_day}})
        return sorted(({"day": d["day"], "page": d["page"], "event": d["event"], "n": d["n"]} for d in found),
                      key=lambda r: (r["day"], r["page"], r["event"]))

    def add_web_session(self, key, install_id, created):
        self.web_sessions.insert_one({"_id": key, "install": install_id, "created": created})

    def web_session(self, key):
        doc = self.web_sessions.find_one({"_id": key})
        return doc and {"install": doc["install"], "created": doc["created"]}

    def remove_web_session(self, key):
        self.web_sessions.delete_one({"_id": key})

    def purge_web_sessions(self, before=None, install_id=None):
        if before is not None:
            self.web_sessions.delete_many({"created": {"$lt": before}})
        if install_id is not None:
            self.web_sessions.delete_many({"install": install_id})

    def set_hidden(self, install_id, hidden):
        self.installs.update_one({"_id": install_id}, {"$set": {"hidden": bool(hidden)}})

    def set_picture(self, install_id, picture):
        self.installs.update_one({"_id": install_id}, {"$set": {"picture": picture}})

    def set_picture_off(self, install_id, off):
        self.installs.update_one({"_id": install_id}, {"$set": {"picture_off": bool(off)}})

    def remove_install(self, install_id):
        self.installs.delete_one({"_id": install_id})

    # -- boards and who is on them

    def board(self, code):
        doc = self.boards.find_one({"_id": code})
        return doc and {"code": doc["_id"], "name": doc["name"], "org": isinstance(doc.get("org_key"), str)}

    def add_board(self, code, name, org_key=None):
        doc = {"_id": code, "name": name}
        if org_key is not None:
            if self.boards.find_one({"org_key": org_key}, {"_id": 1}):
                raise ApiError(409, "an organisation with that name already exists: join it instead")
            doc["org_key"] = org_key
        try:
            self.boards.insert_one(doc)
        except self.duplicate:
            # The code, or, when two people made the same organisation at once, its name.
            if org_key is not None and self.boards.find_one({"org_key": org_key}, {"_id": 1}):
                raise ApiError(409, "an organisation with that name already exists: join it instead")
            return False
        return True

    def orgs(self):
        found = list(self.boards.find({"org_key": {"$type": "string"}}, {"name": 1}))
        counts = {c["_id"]: c["n"] for c in self.memberships.aggregate([
            {"$match": {"board": {"$in": [b["_id"] for b in found]}, "role": {"$ne": "pending"}}}, {"$group": {"_id": "$board", "n": {"$sum": 1}}}])}
        return [{"code": b["_id"], "name": b["name"], "members": counts.get(b["_id"], 0)} for b in found]

    def remove_board(self, code):
        self.boards.delete_one({"_id": code})

    def boards_of(self, install_id):
        roles = {m["board"]: m.get("role") or "member" for m in self.memberships.find({"install": install_id})}
        codes = sorted(roles)
        found = {b["_id"]: b for b in self.boards.find({"_id": {"$in": codes}})}
        return [{"code": code, "name": found[code]["name"], "org": isinstance(found[code].get("org_key"), str), "role": roles[code]}
                for code in codes if code in found]

    def add_member(self, code, install_id, role=None):
        self.memberships.update_one(
            {"board": code, "install": install_id},
            {"$setOnInsert": {"board": code, "install": install_id, "role": role}}, upsert=True
        )

    def set_role(self, code, install_id, role):
        self.memberships.update_one({"board": code, "install": install_id}, {"$set": {"role": role}})

    def role(self, code, install_id):
        doc = self.memberships.find_one({"board": code, "install": install_id})
        return doc and (doc.get("role") or "member")

    def roster(self, code):
        roles = {m["install"]: m.get("role") or "member" for m in self.memberships.find({"board": code})}
        return [{"id": d["_id"], "handle": d["handle"], "role": roles[d["_id"]]}
                for d in self.installs.find({"_id": {"$in": list(roles)}}, {"handle": 1})]

    def remove_member(self, code, install_id):
        self.memberships.delete_one({"board": code, "install": install_id})

    def remove_memberships(self, install_id):
        self.memberships.delete_many({"install": install_id})

    def is_member(self, code, install_id):
        return self.memberships.find_one({"board": code, "install": install_id}, {"_id": 1}) is not None

    def board_has_members(self, code):
        return self.memberships.find_one({"board": code}, {"_id": 1}) is not None

    def on_any_board(self, install_id):
        return self.memberships.find_one({"install": install_id}, {"_id": 1}) is not None

    def member_ids(self, code):
        """Those on the board, without anyone still waiting to be let in."""
        return [m["install"] for m in self.memberships.find({"board": code, "role": {"$ne": "pending"}}, {"install": 1})]

    def members(self, code):
        found = self.installs.find(
            {"_id": {"$in": self.member_ids(code)}}, {"handle": 1, "hidden": 1, "account": 1, "picture": 1, "picture_off": 1})
        return [{"id": d["_id"], "handle": d["handle"], "hidden": bool(d["hidden"]), "account": d.get("account"),
                 "picture": d.get("picture"), "picture_off": bool(d.get("picture_off"))} for d in found]

    # -- days

    def board_days(self, code, first_day, last_day):
        query = {"install": {"$in": self.member_ids(code)}}
        if first_day is not None:
            query["day"] = {"$gte": first_day, "$lte": last_day}
        by_install = {}
        for d in self.days.find(query):
            by_install.setdefault(d["install"], []).append(
                {"day": d["day"], "goal_met": bool(d["goal_met"]), "unranked": bool(d["unranked"]),
                 "modes": {name: m for name, m in d["modes"].items() if name not in OFF_BOARD_MODES},
                 "voice": d.get("voice") or {"dictations": 0, "seconds": 0}}
            )
        return by_install

    def put_day(self, install_id, day, goal_met, reason, modes, voice=None):
        self.days.replace_one(
            {"install": install_id, "day": day},
            {"install": install_id, "day": day, "goal_met": bool(goal_met), "unranked": reason is not None,
             "reason": reason, "modes": modes, "voice": voice or {"dictations": 0, "seconds": 0}},
            upsert=True,
        )

    def delete_days(self, install_id):
        self.days.delete_many({"install": install_id})

    def count(self, what):
        if what == "day_modes":
            return sum(len(d["modes"]) for d in self.days.find({}, {"modes": 1}))
        return getattr(self, what).count_documents({})


# ---------------------------------------------------------------------------------------------
# Signing in. A provider turns the code its site hands back into "<provider>:<account number>",
# and that string is all the service learns or keeps about the person.


class SignInError(Exception):
    pass


def http_json(url, data=None, headers=None):
    """POSTs `data` (a dict, sent as a form) or GETs, and returns the JSON answer."""
    body = urlencode(data).encode() if data is not None else None
    request = urllib.request.Request(url, data=body, headers={"Accept": "application/json", "User-Agent": "flurry-boards", **(headers or {})})
    try:
        with urllib.request.urlopen(request, timeout=8) as response:
            return json.loads(response.read().decode("utf-8"))
    except (urllib.error.URLError, ValueError, TimeoutError) as error:
        raise SignInError(f"{urlsplit(url).hostname} did not answer as expected: {error}")


class GitHub:
    name, title = "github", "GitHub"

    def __init__(self, client_id, client_secret, fetch=http_json):
        self.client_id, self.client_secret, self.fetch = client_id, client_secret, fetch

    def authorize_url(self, state, redirect_uri):
        # No scope: the public profile is all that can be read, and only its id is.
        query = {"client_id": self.client_id, "redirect_uri": redirect_uri, "state": state, "allow_signup": "true"}
        return "https://github.com/login/oauth/authorize?" + urlencode(query)

    def account(self, code, redirect_uri):
        answer = self.fetch("https://github.com/login/oauth/access_token", {
            "client_id": self.client_id, "client_secret": self.client_secret, "code": code, "redirect_uri": redirect_uri,
        })
        token = answer.get("access_token") if isinstance(answer, dict) else None
        if not isinstance(token, str) or not token:
            raise SignInError("GitHub did not accept the sign-in code")
        user = self.fetch("https://api.github.com/user", headers={"Authorization": f"Bearer {token}"})
        number = user.get("id") if isinstance(user, dict) else None
        if not isinstance(number, int) or isinstance(number, bool):
            raise SignInError("GitHub did not say which account signed in")
        return f"github:{number}"


class Google:
    name, title = "google", "Google"

    def __init__(self, client_id, client_secret, fetch=http_json):
        self.client_id, self.client_secret, self.fetch = client_id, client_secret, fetch

    def authorize_url(self, state, redirect_uri):
        # `openid profile`: who is signing in, and their profile picture for the board. The profile
        # also carries a name, which is not read; the email is not asked for.
        query = {
            "client_id": self.client_id, "redirect_uri": redirect_uri, "state": state,
            "response_type": "code", "scope": "openid profile",
        }
        return "https://accounts.google.com/o/oauth2/v2/auth?" + urlencode(query)

    def account(self, code, redirect_uri):
        return self.identity(code, redirect_uri)[0]

    def identity(self, code, redirect_uri):
        """The account, and the address of its profile picture when Google gave one."""
        answer = self.fetch("https://oauth2.googleapis.com/token", {
            "client_id": self.client_id, "client_secret": self.client_secret, "code": code,
            "redirect_uri": redirect_uri, "grant_type": "authorization_code",
        })
        token = answer.get("id_token") if isinstance(answer, dict) else None
        if not isinstance(token, str) or token.count(".") != 2:
            raise SignInError("Google did not accept the sign-in code")
        # The token came straight from Google over TLS in answer to our own secret, so its
        # contents are read without checking the signature again.
        try:
            payload = token.split(".")[1]
            claims = json.loads(base64.urlsafe_b64decode(payload + "=" * (-len(payload) % 4)))
        except (ValueError, UnicodeDecodeError):
            raise SignInError("Google's answer could not be read")
        subject = claims.get("sub") if isinstance(claims, dict) else None
        if claims.get("aud") != self.client_id or claims.get("iss") not in ("https://accounts.google.com", "accounts.google.com"):
            raise SignInError("Google's answer was made for another app")
        if not isinstance(subject, str) or not re.fullmatch(r"[0-9]{1,64}", subject):
            raise SignInError("Google did not say which account signed in")
        picture = claims.get("picture")
        return f"google:{subject}", (picture if isinstance(picture, str) and GOOGLE_PICTURE.fullmatch(picture) else None)


# A Google profile picture's address: their image host, nothing else. The size is asked for at the end.
GOOGLE_PICTURE = re.compile(r"https://lh[0-9]\.googleusercontent\.com/[A-Za-z0-9_\-/=.]{10,400}")
# Pictures are fetched small and never passed on if they are larger than this.
MAX_PICTURE_BYTES = 300 * 1024
PICTURE_TYPES = ("image/png", "image/jpeg", "image/gif", "image/webp")
PICTURE_CACHE = "public, max-age=3600, s-maxage=86400"


def picture_address(member):
    """Where a member's profile picture lives at the provider they signed in with, or None: a
    GitHub account's public avatar by its number, a Google account's by the address Google gave at
    sign-in. None for someone who switched it off, hid their rank, or never signed in."""
    if member.get("hidden") or member.get("picture_off"):
        return None
    account = member.get("account") or ""
    if re.fullmatch(r"github:[0-9]{1,20}", account):
        return f"https://avatars.githubusercontent.com/u/{account[7:]}?s=96&v=4"
    picture = member.get("picture") or ""
    if account.startswith("google:") and GOOGLE_PICTURE.fullmatch(picture):
        return re.sub(r"=s[0-9]+(-c)?$", "", picture) + "=s96-c"
    return None


def http_image(url):
    """A small image from a provider's image host: (content type, bytes), or None."""
    request = urllib.request.Request(url, headers={"User-Agent": "Flurry", "Accept": "image/*"})
    try:
        with urllib.request.urlopen(request, timeout=6) as response:
            kind = (response.headers.get("Content-Type") or "").split(";")[0].strip().lower()
            data = response.read(MAX_PICTURE_BYTES + 1)
    except (OSError, ValueError):
        return None
    if kind not in PICTURE_TYPES or not data or len(data) > MAX_PICTURE_BYTES:
        return None
    return kind, data


class Image:
    """A picture to send as it is."""

    def __init__(self, kind, data):
        self.kind, self.data = kind, data


def providers_from(environment):
    """The providers whose client id and secret are both set, by name."""
    found = {}
    for kind, prefix in ((GitHub, "GITHUB"), (Google, "GOOGLE")):
        client_id = environment.get(f"{prefix}_CLIENT_ID", "")
        client_secret = environment.get(f"{prefix}_CLIENT_SECRET", "")
        if client_id and client_secret:
            found[kind.name] = kind(client_id, client_secret)
    return found


class Page:
    """An HTML answer, for the two steps of signing in that happen in a browser."""

    def __init__(self, title, body):
        self.html = PAGE.format(title=html.escape(title), body=body)


class Redirect:
    def __init__(self, url, cookies=()):
        self.url = url
        # Whole `Set-Cookie` values, sent with the redirect.
        self.cookies = list(cookies)


PAGE = """<!DOCTYPE html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex"><title>{title} · Flurry</title>
<style>
:root {{ color-scheme: light dark; }}
body {{ margin: 0; min-height: 100vh; display: grid; place-items: center; background: Canvas; color: CanvasText;
       font: 17px/1.5 ui-sans-serif, system-ui, -apple-system, sans-serif; }}
main {{ max-width: 420px; padding: 32px 24px; text-align: center; }}
h1 {{ font-size: 24px; margin: 0 0 8px; letter-spacing: -0.01em; }}
p {{ margin: 8px 0; opacity: .8; }}
.code {{ font: 700 40px/1 ui-monospace, Menlo, monospace; letter-spacing: .18em; margin: 22px 0; }}
button {{ font: inherit; font-weight: 600; color: #fff; background: #4f46e5; border: 0; border-radius: 12px;
          padding: 12px 22px; cursor: pointer; margin-top: 10px; }}
</style></head><body><main><h1>{title}</h1>{body}</main></body></html>"""


def is_mongo(address):
    return address.startswith(("mongodb://", "mongodb+srv://"))


def sign(secret, method, path, timestamp, body):
    """Hex HMAC-SHA256 of `method\\npath\\ntimestamp\\nbody`. `path` includes the query string."""
    message = b"\n".join([method.encode(), path.encode(), str(timestamp).encode(), body])
    return hmac.new(secret.encode(), message, hashlib.sha256).hexdigest()


# ---------------------------------------------------------------------------------------------
# Validation


def is_number(value):
    return isinstance(value, (int, float)) and not isinstance(value, bool) and math.isfinite(value)


def number(entry, key, low, high, optional=False):
    value = entry[key]
    if value is None and optional:
        return None
    if not is_number(value) or not low <= value <= high:
        raise ApiError(400, f"{key} must be a number from {low} to {high}")
    return float(value)


def count(entry, key):
    value = entry[key]
    if not isinstance(value, int) or isinstance(value, bool) or not 0 <= value <= 10_000_000:
        raise ApiError(400, f"{key} must be a whole number, 0 or more")
    return value


def validate_day(body):
    """Checks a day's body and returns (modes, goal_met, voice). Anything unexpected is refused, so
    a client cannot store fields the service never agreed to hold. `voice` is optional: a copy of
    Flurry from before dictation was counted does not send it."""
    if not isinstance(body, dict) or set(body) - {"voice"} != {"modes", "goal_met"}:
        raise ApiError(400, "body must have exactly the keys modes and goal_met, and may have voice")
    voice = None
    if "voice" in body:
        entry = body["voice"]
        if not isinstance(entry, dict) or not VOICE_KEYS <= set(entry) <= VOICE_KEYS | VOICE_OPTIONAL:
            raise ApiError(400, "voice must have the keys dictations and seconds, and may have words, counted_seconds and fixes")
        dictations = count(entry, "dictations")
        if dictations > MAX_VOICE_DICTATIONS:
            raise ApiError(400, f"dictations must be {MAX_VOICE_DICTATIONS} or fewer")
        voice = {"dictations": dictations, "seconds": number(entry, "seconds", 0, MAX_VOICE_SECONDS)}
        if "words" in entry or "counted_seconds" in entry:
            if not {"words", "counted_seconds"} <= set(entry):
                raise ApiError(400, "words and counted_seconds go together")
            voice["words"] = count(entry, "words")
            voice["counted_seconds"] = number(entry, "counted_seconds", 0, MAX_VOICE_SECONDS)
            if voice["counted_seconds"] > voice["seconds"] + 1:
                raise ApiError(400, "counted_seconds cannot be more than seconds")
            if voice["words"] > voice["counted_seconds"] / 60 * MAX_SPOKEN_WPM + 20:
                raise ApiError(400, f"more words than {MAX_SPOKEN_WPM} a minute of speaking allows")
        if "fixes" in entry:
            voice["fixes"] = count(entry, "fixes")
            if voice["fixes"] > 100_000:
                raise ApiError(400, "fixes must be 100000 or fewer")
    if not isinstance(body["goal_met"], bool):
        raise ApiError(400, "goal_met must be true or false")
    if not isinstance(body["modes"], dict):
        raise ApiError(400, "modes must be an object")
    modes = {}
    for mode, entry in body["modes"].items():
        if mode not in MODES:
            raise ApiError(400, f"unknown mode {mode!r}")
        if not isinstance(entry, dict) or set(entry) != MODE_KEYS:
            raise ApiError(400, f"{mode} must have exactly the keys {', '.join(sorted(MODE_KEYS))}")
        modes[mode] = {
            "net_wpm": number(entry, "net_wpm", 0, 300, optional=True),
            "accuracy": number(entry, "accuracy", 0, 1, optional=True),
            "active_minutes": number(entry, "active_minutes", 0, 960),
            "clean_words": count(entry, "clean_words"),
            "median_burst_wpm": number(entry, "median_burst_wpm", 0, 300, optional=True),
            "burst_count": count(entry, "burst_count"),
            "rhythm": number(entry, "rhythm", 0, 1000, optional=True),
        }
    modes = {mode: m for mode, m in modes.items() if mode not in OFF_BOARD_MODES}
    return modes, body["goal_met"], voice


def plausibility(modes):
    """Why a day cannot be ranked, or None when nothing about it looks machine-made."""
    for mode, m in modes.items():
        if m["net_wpm"] is not None and m["net_wpm"] > MAX_PLAUSIBLE_NET_WPM:
            return f"net speed over {MAX_PLAUSIBLE_NET_WPM} WPM in {mode}"
        if m["active_minutes"] >= RHYTHM_CHECK_MINUTES:
            # Half an hour of typing always yields a rhythm figure, so a missing one is treated
            # like an inhuman one: leaving it out must not be a way past the check.
            if m["rhythm"] is None:
                return f"no rhythm figure for {mode}"
            if m["rhythm"] < MIN_HUMAN_RHYTHM:
                return f"near-identical key intervals in {mode}"
    return None


def parse_day(text):
    if not DAY.fullmatch(text):
        raise ApiError(400, "day must be yyyy-mm-dd")
    try:
        return datetime.date.fromisoformat(text)
    except ValueError:
        raise ApiError(400, "day is not a real date")


def week_range(text):
    """`yyyy-Www` to its Monday and Sunday as day strings."""
    match = WEEK.fullmatch(text)
    if not match:
        raise ApiError(400, "week must be yyyy-Www or all")
    try:
        monday = datetime.date.fromisocalendar(int(match.group(1)), int(match.group(2)), 1)
    except ValueError:
        raise ApiError(400, "week is not a real week")
    return monday.isoformat(), (monday + datetime.timedelta(days=6)).isoformat()


def period_range(text):
    """A board's period to its first and last day, and the first and last day of the period before
    it: a week (`yyyy-Www`), a day (`yyyy-mm-dd`) or a month (`yyyy-mm`)."""
    one = datetime.timedelta(days=1)
    if WEEK.fullmatch(text):
        first, last = (datetime.date.fromisoformat(d) for d in week_range(text))
        earlier = (first - 7 * one, first - one)
    elif DAY.fullmatch(text):
        first = last = parse_day(text)
        earlier = (first - one, first - one)
    elif MONTH.fullmatch(text):
        try:
            first = datetime.date(int(text[:4]), int(text[5:]), 1)
        except ValueError:
            raise ApiError(400, "month is not a real month")
        last = (first.replace(day=28) + 4 * one).replace(day=1) - one
        before = first - one
        earlier = (before.replace(day=1), before)
    else:
        raise ApiError(400, "the period must be a week (yyyy-Www), a day (yyyy-mm-dd), a month (yyyy-mm) or all")
    return first.isoformat(), last.isoformat(), earlier[0].isoformat(), earlier[1].isoformat()


def current_week(today=None):
    year, week, _ = (today or datetime.datetime.now(datetime.timezone.utc).date()).isocalendar()
    return f"{year}-W{week:02d}"


# ---------------------------------------------------------------------------------------------
# Ranking


def weighted_median(pairs):
    """The lowest value at which half of the total weight is reached. `pairs` is (value, weight)."""
    pairs = sorted((value, weight) for value, weight in pairs if weight > 0)
    total = sum(weight for _, weight in pairs)
    if total <= 0:
        return None
    running = 0
    for value, weight in pairs:
        running += weight
        if running * 2 >= total:
            return value
    return pairs[-1][0]


def figure(metric, mode_rows, goal_days):
    """One member's value for a metric, from their ranked days in the period."""
    if metric == "speed":
        value = weighted_median(
            (r["median_burst_wpm"], r["burst_count"]) for r in mode_rows if r["median_burst_wpm"] is not None
        )
        return None if value is None else round(value, 1)
    if metric == "accuracy":
        rows = [r for r in mode_rows if r["accuracy"] is not None and r["active_minutes"] > 0]
        weight = sum(r["active_minutes"] for r in rows)
        if weight <= 0:
            return None
        return round(sum(r["accuracy"] * r["active_minutes"] for r in rows) / weight, 4)
    return goal_days


VOICE_REASONS = {
    "voice_saved": "no typing speed in the last %d days to compare with" % TYPING_SPEED_DAYS,
    "voice_faster": "no typing speed in the last %d days to compare with" % TYPING_SPEED_DAYS,
    "voice_speed": "word counting is off, so there is no voice speed",
    "voice_share": "no speaking time recorded",
}


def voice_figures(days, speed_source, active_minutes):
    """Every voice measure for one member over a period, from the dictation numbers of each day.

    Dictation does not depend on how the typing looked, so every day sent counts, and someone who
    only dictates has no active typing minutes at all. Words are measured where the person's Mac
    counted them and reckoned otherwise from speaking time, at the pace they were measured speaking
    at or else at SPOKEN_WPM; `measured` says whether every second spoken had its words counted.
    `speed_source` is the ranked days the person's typing speed is read from."""
    spoke = [d.get("voice") or {} for d in days]
    dictations = sum(v.get("dictations", 0) for v in spoke)
    seconds = sum(v.get("seconds", 0) for v in spoke)
    counted_words = sum(v.get("words", 0) for v in spoke)
    counted_seconds = min(seconds, sum(v.get("counted_seconds", 0) for v in spoke))
    fixes = sum(v.get("fixes", 0) for v in spoke)
    speed = counted_words / (counted_seconds / 60) if counted_seconds >= 1 and counted_words > 0 else None
    words = counted_words + (seconds - counted_seconds) / 60 * (speed or SPOKEN_WPM)
    measured = counted_words > 0 and counted_seconds >= seconds - 0.5
    typing = figure("speed", [m for d in speed_source for m in d["modes"].values()], 0)
    # A fix is a delete key and the key retyped, each at the person's own pace of five keys a word.
    fix_seconds = fixes * 2 * 60 / (typing * 5) if typing else 0
    values = {
        "voice": round(seconds / 60, 1),
        "voice_count": dictations,
        "voice_avg": round(seconds / dictations, 1) if dictations else None,
        "voice_days": sum(1 for v in spoke if v.get("dictations", 0) > 0),
        "voice_speed": round(speed, 1) if speed else None,
        "voice_fix": round(fixes / words * 100, 1) if words >= 1 else None,
        "voice_share": round(seconds / (seconds + active_minutes * 60), 4) if seconds > 0 else None,
        "voice_saved": None, "voice_faster": None,
    }
    if typing and seconds > 0:
        values["voice_saved"] = round(max(0.0, words / typing - seconds / 60 - fix_seconds / 60), 1)
        values["voice_faster"] = round(words / ((seconds + fix_seconds) / 60) / typing, 1)
    return {"values": values, "dictations": dictations, "minutes": values["voice"], "measured": measured}


def standing(days, mode, metric, speed_days=None):
    """A member's figure for the period from their days in it, and why they are not ranked if
    they are not."""
    ranked = [d for d in days if not d["unranked"]]
    unranked_days = len(days) - len(ranked)
    mode_rows = [m for d in ranked for name, m in d["modes"].items() if mode == "all" or name == mode]
    active = round(sum(r["active_minutes"] for r in mode_rows), 1)
    if metric in VOICE_METRICS:
        v = voice_figures(days, ranked if speed_days is None else [d for d in speed_days if not d["unranked"]], active)
        value, reason = v["values"].get(metric), None
        if v["dictations"] <= 0:
            value, reason = None, "no dictations in the period"
        elif value is None:
            reason = VOICE_REASONS.get(metric, "no figure for this measure yet")
        return {"value": value, "active_minutes": active, "unranked_days": unranked_days, "reason": reason,
                "dictations": v["dictations"], "minutes": v["minutes"], "measured": v["measured"]}

    # Consistency is the days with typing in the mode. It used to be the days a person met their
    # own daily goal; hardly anyone sets one, so everybody stood at nought and shared first place.
    typed_days = sum(1 for d in ranked if any(m["active_minutes"] > 0 for name, m in d["modes"].items() if mode == "all" or name == mode))
    value = figure(metric, mode_rows, typed_days)

    reason = None
    if active < MIN_ACTIVE_MINUTES:
        reason = f"{active:g} of the {MIN_ACTIVE_TEXT} needed"
        if unranked_days:
            reason += f"; {unranked_days} day(s) left out by the plausibility check"
    elif value is None:
        reason = "no figure for this metric yet"
    return {"value": value, "active_minutes": active, "unranked_days": unranked_days, "reason": reason}


def order_of(metric):
    """The sort key that puts the best first: the highest value, or for a few measures the lowest."""
    sign = 1 if metric in LOWER_IS_BETTER else -1
    return lambda r: (sign * r["value"], r["handle"].lower())


def ranked_rows(members, days, mode, metric):
    """The visible, ranked members in order, each with its rank. Equal values share a rank; the
    next rank skips, as 1, 1, 3."""
    visible = []
    for member in members:
        if member["hidden"]:
            continue
        s = standing(days.get(member["id"], []), mode, metric)
        if s["reason"] is None:
            visible.append({"id": member["id"], "handle": member["handle"], "value": s["value"]})
    visible.sort(key=order_of(metric))
    rows = []
    for index, row in enumerate(visible):
        rank = rows[-1]["rank"] if rows and rows[-1]["value"] == row["value"] else index + 1
        rows.append(dict(row, rank=rank))
    return rows


def period_detail(member_days, first_day, last_day, mode):
    """What the public table shows beside a member's figure for a period: which of its days, first
    to last, had ranked typing in the mode, and the speed and accuracy over the period."""
    start = datetime.date.fromisoformat(first_day)
    length = (datetime.date.fromisoformat(last_day) - start).days + 1
    ranked = [d for d in member_days if not d["unranked"]]
    typed = [False] * length
    for d in ranked:
        active = sum(m["active_minutes"] for name, m in d["modes"].items() if mode == "all" or name == mode)
        offset = (datetime.date.fromisoformat(d["day"]) - start).days
        if active > 0 and 0 <= offset < length:
            typed[offset] = True
    mode_rows = [m for d in ranked for name, m in d["modes"].items() if mode == "all" or name == mode]
    spoke = [False] * length
    for d in member_days:
        offset = (datetime.date.fromisoformat(d["day"]) - start).days
        if d.get("voice", {}).get("dictations", 0) > 0 and 0 <= offset < length:
            spoke[offset] = True
    return {"days": typed, "speed": figure("speed", mode_rows, 0), "accuracy": figure("accuracy", mode_rows, 0), "voice_days": spoke}


def board_view(store, caller, board, week, mode, metric, full=False):
    """The board as one person sees it. `caller` is None for the public page, which gets the
    rows and no `you`. `full` gives a signed-in person on the website the public page's detail
    for a board they are on, with their `you` as well."""
    # `week` names the period: a week, and since the board gained days and months, a day or a month.
    if week == "all":
        first_day = last_day = None
    else:
        first_day, last_day, earlier_first, earlier_last = period_range(week)
    members = store.members(board["code"])
    days = store.board_days(board["code"], first_day, last_day)
    # Time saved compares with each person's typing speed over the 30 days up to the period's end.
    speed_days = None
    if metric == "voice_saved" and last_day is not None:
        start = (datetime.date.fromisoformat(last_day) - datetime.timedelta(days=TYPING_SPEED_DAYS - 1)).isoformat()
        speed_days = store.board_days(board["code"], min(start, first_day), last_day)

    def speed_of(member_id):
        return None if speed_days is None else speed_days.get(member_id, [])

    rows, waiting, standings = rank_members(members, days, mode, metric, speed_days)

    view = {
        "board": {"code": board["code"], "name": board["name"]},
        "week": week, "mode": mode, "metric": metric, "notice": NOTICE, "rows": rows[:MAX_ROWS],
    }
    if caller is None or full:
        view["ranked"] = len(rows)
        # The public page lists everyone who is on the board and not hidden, so the table is whole:
        # those not ranked yet come after the ranks, most typing first, with no figure shown.
        waiting.sort(key=lambda r: (-r["active_minutes"], r["handle"].lower()))
        view["waiting"] = waiting[:MAX_ROWS]
        view["minimum_active_minutes"] = MIN_ACTIVE_MINUTES
        if first_day is not None:
            # For a day, a week or a month the public table also shows, per row: the days typed, the
            # period's speed and accuracy, and the rank held in the period before (None for someone
            # not ranked then).
            by_handle = {member["handle"]: member["id"] for member in members}
            earlier = store.board_days(board["code"], earlier_first, earlier_last)
            previous = {r["handle"]: r["rank"] for r in ranked_rows(members, earlier, mode, metric)}
            for row in view["rows"]:
                detail = period_detail(days.get(by_handle[row["handle"]], []), first_day, last_day, mode)
                # The voice board marks the days someone dictated; the other boards the days they typed.
                # Which days someone dictated is said nowhere but on the voice board.
                spoke = detail.pop("voice_days")
                if metric in VOICE_METRICS:
                    detail["days"] = spoke
                row.update(detail)
                row["previous_rank"] = previous.get(row["handle"])
        # Whether there is a profile picture to ask `/v1/public/avatar/<handle>` for.
        pictured = {member["handle"] for member in members if picture_address(member)}
        for row in view["rows"] + view["waiting"]:
            row["picture"] = row["handle"] in pictured
    if caller is None:
        return view
    member = next(m for m in members if m["id"] == caller["id"])
    view["you"] = own_place(member, standings[caller["id"]], [r["value"] for r in rows], metric)
    return view


def rank_members(members, days, mode, metric, speed_days=None):
    """One ranking, worked out once for everybody: the visible rows in order with their ranks, those
    on the board and not ranked yet, and every member's own standing by id."""
    visible, waiting, standings = [], [], {}
    for member in members:
        s = standing(days.get(member["id"], []), mode, metric, None if speed_days is None else speed_days.get(member["id"], []))
        standings[member["id"]] = s
        if member["hidden"]:
            continue
        if s["reason"] is None:
            visible.append({"handle": member["handle"], "value": s["value"], "active_minutes": s["active_minutes"],
                            "dictations": s.get("dictations"), "minutes": s.get("minutes"), "measured": s.get("measured")})
        elif metric not in VOICE_METRICS:
            # On the board, not ranked yet: too little typing in the period, or no figure for this metric.
            # The voice board lists only those who dictated; everyone else is simply not on it.
            waiting.append({"handle": member["handle"], "active_minutes": s["active_minutes"]})

    visible.sort(key=order_of(metric))
    rows = []
    for index, row in enumerate(visible):
        # Equal values share a rank; the next rank skips, as 1, 1, 3.
        rank = rows[-1]["rank"] if rows and rows[-1]["value"] == row["value"] else index + 1
        rows.append({"rank": rank, "handle": row["handle"], "value": row["value"], "active_minutes": row["active_minutes"]})
        if metric in VOICE_METRICS:
            rows[-1]["dictations"] = row["dictations"]
            rows[-1]["minutes"] = row["minutes"]
            # False when some of the words behind the figure were reckoned from speaking time.
            rows[-1]["measured"] = bool(row["measured"])
    return rows, waiting, standings


def own_place(member, s, values, metric):
    """One member's own line of a ranking: their figure, and the place they hold among the visible
    rows, whose values are `values`, or would hold while hidden."""
    you = {
        "handle": member["handle"], "value": s["value"], "active_minutes": s["active_minutes"],
        "hidden": bool(member["hidden"]), "ranked": False, "rank": None, "reason": s["reason"],
    }
    if s["reason"] is None:
        better = (lambda v: v < s["value"]) if metric in LOWER_IS_BETTER else (lambda v: v > s["value"])
        you["rank"] = 1 + sum(1 for v in values if better(v))
        if member["hidden"]:
            you["reason"] = "your rank is hidden"
        else:
            you["ranked"] = True
    return you


def board_snapshot(store, board, week):
    """Every ranking the app shows for one board, worked out from two readings of it: this week and
    all time, each over all typing and every mode, by each of the three typing measures, and the
    voice ranking. What depends on who is asking is left out: `snapshot_views` adds that."""
    first_day, last_day, _, _ = period_range(week)
    members = store.members(board["code"])
    periods = {week: store.board_days(board["code"], first_day, last_day), "all": store.board_days(board["code"], None, None)}
    # Time saved over the week compares with typing over the 30 days up to its end.
    start = (datetime.date.fromisoformat(last_day) - datetime.timedelta(days=TYPING_SPEED_DAYS - 1)).isoformat()
    speed_days = {week: store.board_days(board["code"], min(start, first_day), last_day), "all": None}
    views = []
    for period, days in periods.items():
        wanted = [(mode, metric) for mode in ("all",) + RANKED_MODES for metric in ("speed", "accuracy", "consistency")]
        wanted.append(("all", "voice_saved"))
        for mode, metric in wanted:
            rows, waiting, standings = rank_members(members, days, mode, metric, speed_days[period] if metric == "voice_saved" else None)
            view = {"week": period, "mode": mode, "metric": metric, "rows": rows[:RANKS_ROWS],
                    "values": [r["value"] for r in rows], "standings": standings}
            if board["code"] == GLOBAL_BOARD and period == week and mode == "all" and metric == "speed":
                # Those not ranked yet, most typing first: `flurry board` lists them under the ranks.
                waiting.sort(key=lambda r: (-r["active_minutes"], r["handle"].lower()))
                view["waiting"] = waiting[:RANKS_ROWS]
            views.append(view)
    return {"members": {m["id"]: m for m in members}, "views": views}


def snapshot_views(snapshot, board, caller):
    """The snapshot's rankings as one member sees them, each with their own `you`."""
    member = snapshot["members"].get(caller["id"])
    if member is None:
        return []
    out = []
    for view in snapshot["views"]:
        s = view["standings"].get(caller["id"])
        if s is None:
            continue
        mine = {"board": {"code": board["code"], "name": board["name"]}, "week": view["week"], "mode": view["mode"],
                "metric": view["metric"], "notice": NOTICE, "rows": view["rows"],
                "you": own_place(member, s, view["values"], view["metric"])}
        if "waiting" in view:
            mine["waiting"] = view["waiting"]
        out.append(mine)
    return out


# ---------------------------------------------------------------------------------------------
# Statistics. The public Stats page: totals for everyone on the global board and a few awards,
# from the same days the ranking reads, with the same exclusions (hidden members, days that look
# machine-typed) and nothing the service does not already hold.

# Speed in words per minute means something only where words are checked against a dictionary.
CODE_MODES = ("coding", "terminal")
WEEKDAYS = 7
# What each award is for. `blurb` is finished with where the figures come from: "in the week" or
# "across all time".
AWARDS = (
    ("marathoner", "Marathoner", "Most minutes of active typing {span}", "min"),
    ("wordsmith", "Wordsmith", "Most clean words typed {span}", "words"),
    ("sharpshooter", "Sharpshooter", "Highest accuracy {span}, weighted by active minutes", "%"),
    ("sprinter", "Sprinter", "Highest median burst speed on a single day {span}, in sentences", "wpm"),
    ("metronome", "Metronome", "Least variation in the gaps between keystrokes {span}, weighted by active minutes", "% variation"),
    ("regular", "Regular", "Most days on their daily goal {span}", "days"),
    ("polyglot", "All-rounder", f"Most kinds of typing with at least {MIN_ACTIVE_TEXT} each {{span}}", "modes"),
)


def weighted_mean(pairs):
    """The mean of (value, weight) pairs, or None when there is no weight."""
    weight = sum(w for _, w in pairs)
    return None if weight <= 0 else sum(v * w for v, w in pairs) / weight


def person_figures(handle, days):
    """One member's figures for the period from their counted days."""
    p = {"handle": handle, "minutes": 0.0, "words": 0, "goal_days": sum(1 for d in days if d["goal_met"]),
         "accuracy": [], "rhythm": [], "burst": None, "modes": {}}
    for d in days:
        for name, m in d["modes"].items():
            minutes = m["active_minutes"]
            p["minutes"] += minutes
            p["words"] += m["clean_words"]
            p["modes"][name] = p["modes"].get(name, 0.0) + minutes
            if m["accuracy"] is not None and minutes > 0:
                p["accuracy"].append((m["accuracy"], minutes))
            # A rhythm under the plausibility floor is what a macro's looks like; it cannot win.
            if m["rhythm"] is not None and minutes > 0 and m["rhythm"] >= MIN_HUMAN_RHYTHM:
                p["rhythm"].append((m["rhythm"], minutes))
            if name not in CODE_MODES and m["median_burst_wpm"] is not None and m["burst_count"] > 0:
                p["burst"] = max(p["burst"] or 0.0, m["median_burst_wpm"])
    return p


def award_winners(people, week):
    """The winner of each award among members with enough active time. Ties go to the handle
    that sorts first, so the answer does not depend on the order the store returns people in."""
    span = "across all time" if week == "all" else "in the week"
    figures = {
        "marathoner": lambda p: round(p["minutes"], 1),
        "wordsmith": lambda p: p["words"] or None,
        "sharpshooter": lambda p: None if (a := weighted_mean(p["accuracy"])) is None else round(a * 100, 1),
        "sprinter": lambda p: None if p["burst"] is None else round(p["burst"], 1),
        "metronome": lambda p: None if (r := weighted_mean(p["rhythm"])) is None else round(r * 100, 1),
        "regular": lambda p: p["goal_days"] or None,
        # One kind of typing is not being an all-rounder.
        "polyglot": lambda p: (n if (n := sum(1 for v in p["modes"].values() if round(v, 1) >= MIN_ACTIVE_MINUTES)) >= 2 else None),
    }
    lowest_wins = {"metronome"}
    qualified = [p for p in people if round(p["minutes"], 1) >= MIN_ACTIVE_MINUTES]
    awards = []
    for key, title, blurb, unit in AWARDS:
        entries = [(figures[key](p), p["handle"]) for p in qualified]
        entries = [(value, handle) for value, handle in entries if value is not None]
        if not entries:
            continue
        sign = 1 if key in lowest_wins else -1
        value, handle = min(entries, key=lambda e: (sign * e[0], e[1].lower(), e[1]))
        awards.append({"key": key, "title": title, "blurb": blurb.format(span=span), "handle": handle, "value": value, "unit": unit})
    return awards


def stats_view(store, board, week):
    """The global board's statistics for a week (or all time), in one pass over its days."""
    if week == "all":
        first_day = last_day = None
    else:
        first_day, last_day = week_range(week)
    members = store.members(board["code"])
    days = store.board_days(board["code"], first_day, last_day)

    totals = {"active_minutes": 0.0, "clean_words": 0, "bursts": 0, "days_on_goal": 0}
    weekdays = [0.0] * WEEKDAYS
    by_mode = {}
    people = []
    for member in members:
        if member["hidden"]:
            continue
        counted = [d for d in days.get(member["id"], []) if not d["unranked"] and d["modes"]]
        if not counted:
            continue
        people.append(person_figures(member["handle"], counted))
        totals["days_on_goal"] += sum(1 for d in counted if d["goal_met"])
        for d in counted:
            weekday = datetime.date.fromisoformat(d["day"]).weekday()
            for name, m in d["modes"].items():
                totals["active_minutes"] += m["active_minutes"]
                totals["clean_words"] += m["clean_words"]
                totals["bursts"] += m["burst_count"]
                weekdays[weekday] += m["active_minutes"]
                row = by_mode.setdefault(name, {"minutes": 0.0, "wpm": []})
                row["minutes"] += m["active_minutes"]
                if m["net_wpm"] is not None and m["active_minutes"] > 0:
                    row["wpm"].append((m["net_wpm"], m["active_minutes"]))

    modes = []
    for name, row in sorted(by_mode.items(), key=lambda item: (-item[1]["minutes"], item[0])):
        if row["minutes"] <= 0:
            continue
        entry = {
            "mode": name, "active_minutes": round(row["minutes"], 1),
            "share": round(row["minutes"] / totals["active_minutes"], 4),
        }
        speed = None if name in CODE_MODES else weighted_mean(row["wpm"])
        if speed is not None:
            entry["net_wpm"] = round(speed, 1)
        modes.append(entry)

    totals["active_minutes"] = round(totals["active_minutes"], 1)
    return {
        "week": week, "notice": NOTICE, "typists": len(people), "totals": totals, "modes": modes,
        "weekdays": [round(v, 1) for v in weekdays], "awards": award_winners(people, week),
    }


# ---------------------------------------------------------------------------------------------
# Requests


class Service:
    """The API, apart from HTTP framing. One instance serves every request. With SQLite each
    request opens its own connection and runs in one transaction; with MongoDB every request
    shares one store."""

    def __init__(self, address, clock=time.time, providers=None, public_url="", open_registration=True, fetch_image=http_image,
                 owners=(), also_at=()):
        """`providers` are the ways to sign in, by name. `public_url` is this service's own
        address as browsers reach it (`https://host`), which the providers send people back to.
        `open_registration` lets anyone take a handle without signing in: right for a server of
        your own, off for the public one."""
        self.address = address
        self.clock = clock
        self.providers = providers or {}
        self.public_url = public_url.rstrip("/")
        self.open_registration = open_registration
        # Handle names of the people who run this server. As admins of an organisation they may add
        # people who have not asked to join it.
        self.owners = {name.lower() for name in owners}
        # Other addresses this same site answers at ("https://flurry.example.dev"). GitHub and Google
        # return people to `public_url` alone, so a website sign-in begun at one of these is carried
        # over there and handed back: see `start_web`.
        self.also_at = {address.rstrip("/") for address in also_at if address.startswith("https://") or address.startswith("http://")}
        # Rankings worked out lately, by board and week, so that a thousand Macs asking within the
        # same two minutes are answered from one reading of the board. Kept in this process only.
        self.snapshots = {}
        self.fetch_image = fetch_image
        self.shared = MongoStore(address) if is_mongo(address) else None
        if self.shared is None:
            SqliteStore(address).close()

    def open(self):
        return self.shared or SqliteStore(self.address)

    def handle(self, method, target, headers, body):
        """Returns (status, JSON-ready object). `target` is the request path with its query."""
        store = self.open()
        try:
            store.begin()
            try:
                result = self.route(store, method, target, headers, body)
                store.commit()
                return result
            except BaseException:
                store.rollback()
                raise
        except ApiError as error:
            return error.status, {"error": error.message}
        finally:
            store.close()

    def authenticate(self, store, method, target, headers, body):
        install_id = headers.get("X-Flurry-Install", "")
        timestamp = headers.get("X-Flurry-Timestamp", "")
        signature = headers.get("X-Flurry-Signature", "")
        refused = ApiError(401, "request is not signed by a known install")
        if not install_id or not timestamp.isdigit() or not signature:
            raise refused
        if abs(self.clock() - int(timestamp)) > MAX_CLOCK_SKEW_SECONDS:
            raise ApiError(401, "timestamp is more than 5 minutes off")
        install = store.install(install_id)
        # An unknown install is checked against a throwaway secret, so it takes as long to refuse
        # as a wrong signature does.
        secret = install["secret"] if install else secrets.token_hex(32)
        expected = sign(secret, method, target, timestamp, body)
        if not hmac.compare_digest(expected.encode(), signature.encode()) or install is None:
            raise refused
        return install

    def route(self, store, method, target, headers, body):
        parts = urlsplit(target)
        segments = [s for s in parts.path.split("/") if s]
        if len(segments) < 2 or segments[0] != "v1":
            raise ApiError(404, "no such endpoint")
        segments = segments[1:]
        query = parse_qs(parts.query)

        if segments == ["installs"] and method == "POST":
            if not self.open_registration:
                raise ApiError(403, "this server signs people in with GitHub or Google: run `flurry board signin`")
            return self.register(store, parse_json(body))
        if segments[0] == "auth":
            return self.sign_in(store, method, segments[1:], query, headers, body)
        if segments[0] == "web":
            return self.web(store, method, segments[1:], query, headers)
        if len(segments) == 2 and segments[0] == "handles" and method == "GET":
            if not HANDLE.fullmatch(segments[1]):
                raise ApiError(400, "a handle name is 3 to 24 of A-Z a-z 0-9 _ -")
            return 200, {"handle": segments[1], "available": not store.handle_taken(segments[1])}
        # The two things anyone may read: the global board, without a `you`, and its statistics.
        if segments == ["public", GLOBAL_BOARD] and method == "GET":
            return 200, self.view(store, None, self.board(store, GLOBAL_BOARD), query)
        # And the profile picture beside a name on it, passed on from GitHub or Google so that a
        # visitor's browser talks to this site alone and the address does not give the account away.
        if len(segments) == 3 and segments[:2] == ["public", "avatar"] and method == "GET":
            return self.avatar(store, segments[2])
        if segments == ["public", "hit"] and method == "POST":
            return self.hit(store, parse_json(body))
        if segments == ["public", "stats"] and method == "GET":
            return 200, stats_view(store, self.board(store, GLOBAL_BOARD), query.get("week", [current_week()])[0])

        caller = self.authenticate(store, method, target, headers, body)

        if segments == ["me"]:
            if method == "GET":
                return self.me(store, caller)
            if method == "PUT":
                return self.set_hidden(store, caller, parse_json(body))
            if method == "DELETE":
                return self.delete_me(store, caller)
        elif segments == ["orgs"] and method == "GET":
            return 200, {"orgs": sorted(store.orgs(), key=lambda o: (-o["members"], o["name"].lower()))[:MAX_ORGS]}
        elif segments == ["orgs"] and method == "POST":
            return self.create_org(store, caller, parse_json(body))
        elif len(segments) == 3 and segments[0] == "orgs" and segments[2] == "members" and method == "GET":
            return self.org_members(store, caller, segments[1])
        elif len(segments) == 3 and segments[0] == "orgs" and segments[2] == "members" and method == "POST":
            return self.org_change(store, caller, segments[1], parse_json(body))
        elif segments == ["boards"] and method == "POST":
            return self.create_board(store, caller, parse_json(body))
        elif len(segments) == 2 and segments[0] == "boards" and method == "GET":
            return self.read_board(store, caller, segments[1], query)
        elif len(segments) == 3 and segments[0] == "boards" and segments[2] == "join" and method == "POST":
            return self.join(store, caller, segments[1])
        elif len(segments) == 3 and segments[0] == "boards" and segments[2] == "membership" and method == "DELETE":
            return self.leave(store, caller, segments[1])
        elif segments == ["ranks"] and method == "GET":
            return self.ranks(store, caller, query)
        elif segments == ["days"] and method == "POST":
            return self.put_days(store, caller, parse_json(body))
        elif len(segments) == 2 and segments[0] == "days" and method == "PUT":
            return self.put_day(store, caller, segments[1], parse_json(body))
        raise ApiError(404, "no such endpoint")

    # -- signing in
    #
    # The app asks for a session and opens its `url` in the browser. The person signs in at
    # GitHub or Google, comes back to a page showing the session's code, checks it against the
    # one the app shows and presses Continue. Meanwhile the app asks how the session is doing,
    # proving it is the one that started it with the session's token, and at the end is handed
    # the credentials every other request is signed with. The code and the button are there so
    # that a link sent by someone else cannot sign their Flurry in as you.

    def sign_in(self, store, method, segments, query, headers, body):
        if segments == ["sessions"] and method == "POST":
            return self.start_session(store, parse_json(body))
        if segments == ["web", "finish"] and method == "GET":
            return self.finish_web(store, query, headers)
        if len(segments) == 2 and segments[0] == "web" and method == "GET":
            return self.start_web(store, segments[1], query, headers)
        if len(segments) == 2 and segments[0] == "callback" and method == "GET":
            return self.callback(store, segments[1], query, headers)
        if len(segments) >= 2 and segments[0] == "sessions":
            session = store.session(segments[1])
            if session is None or self.clock() - session["created"] > SESSION_SECONDS:
                raise ApiError(410, "that sign-in has expired; start again from Flurry")
            rest = segments[2:]
            if rest == ["go"] and method == "GET":
                return 302, Redirect(self.provider(session["provider"]).authorize_url(session["id"], self.redirect_uri(session["provider"])))
            if rest == ["confirm"] and method == "POST":
                return self.confirm(store, session, body)
            token = headers.get("X-Flurry-Session-Token", "")
            if not hmac.compare_digest(token.encode(), session["token"].encode()):
                raise ApiError(401, "that sign-in was started somewhere else")
            if rest == [] and method == "GET":
                return self.poll(store, session)
            if rest == ["register"] and method == "POST":
                return self.register_account(store, session, parse_json(body))
        raise ApiError(404, "no such endpoint")

    def provider(self, name):
        if name not in ("github", "google"):
            raise ApiError(400, "provider must be github or google")
        if name not in self.providers or not self.public_url:
            raise ApiError(503, f"{name} sign-in is not set up on this server")
        return self.providers[name]

    def redirect_uri(self, name):
        return f"{self.public_url}/v1/auth/callback/{name}"

    def start_session(self, store, body):
        if not isinstance(body, dict) or set(body) != {"provider"} or not isinstance(body["provider"], str):
            raise ApiError(400, "body must be {\"provider\": \"github\" or \"google\"}")
        self.provider(body["provider"])
        store.purge_sessions(self.clock() - SESSION_SECONDS)
        session = {
            "id": secrets.token_urlsafe(24), "token": secrets.token_hex(32), "provider": body["provider"],
            "code": "".join(secrets.choice(CODE_ALPHABET) for _ in range(SIGNIN_CODE_LENGTH)).upper(),
            "status": "pending", "account": None, "confirm": None, "created": self.clock(),
        }
        store.add_session(session)
        return 201, {
            "session": session["id"], "token": session["token"], "code": session["code"],
            "url": f"{self.public_url}/v1/auth/sessions/{session['id']}/go", "expires_in": SESSION_SECONDS,
        }

    # -- signing in on the website
    #
    # Only to look: someone who already has a handle name sees their organisation's board in the
    # browser. Nothing is created here. An account Flurry has never seen is sent to the install
    # instructions, because a place on the board comes from typing measured on a Mac.

    def cookie(self, name, value, seconds, path="/"):
        secure = "; Secure" if self.public_url.startswith("https://") else ""
        return f"{name}={value}; Max-Age={seconds}; Path={path}; HttpOnly; SameSite=Lax{secure}"

    @staticmethod
    def cookies_of(headers):
        found = {}
        for part in (headers.get("Cookie") or "").split(";"):
            name, _, value = part.strip().partition("=")
            if name:
                found[name] = value
        return found

    def origin_of(self, headers):
        """The address the browser asked: one of `also_at`, or None for `public_url` and anything else."""
        host = (headers.get("X-Forwarded-Host") or headers.get("Host") or "").split(",")[0].strip().lower()
        for address in self.also_at:
            if urlsplit(address).netloc.lower() == host:
                return address
        return None

    def start_web(self, store, name, query=None, headers=None):
        provider = self.provider(name)
        query, headers = query or {}, headers or {}
        store.purge_sessions(self.clock() - SESSION_SECONDS)
        here = self.origin_of(headers)
        if here is not None:
            # Begun at another of this site's addresses. The providers return people to the main
            # one, so the trip is made from there. A secret stays behind in this browser, and only
            # its hash travels: whoever comes back for the sign-in has to hold the secret.
            secret = secrets.token_hex(32)
            bind = hashlib.sha256(secret.encode()).hexdigest()
            return 302, Redirect(f"{self.public_url}/v1/auth/web/{name}?" + urlencode({"back": here, "bind": bind}),
                                 [self.cookie(HANDOFF_COOKIE, secret, SESSION_SECONDS, "/v1/auth")])
        back, bind = query.get("back", [""])[0], query.get("bind", [""])[0]
        carried = ""
        if back or bind:
            if back not in self.also_at or not re.fullmatch(r"[0-9a-f]{64}", bind):
                raise ApiError(400, "that sign-in did not start at one of this site's addresses")
            carried = back + " " + bind
        session = {
            "id": secrets.token_urlsafe(24), "token": secrets.token_hex(32), "provider": name, "code": carried,
            "status": "web", "account": None, "confirm": None, "created": self.clock(),
        }
        store.add_session(session)
        return 302, Redirect(provider.authorize_url(session["id"], self.redirect_uri(name)),
                             [self.cookie(SIGNIN_COOKIE, session["token"], SESSION_SECONDS, "/v1/auth")])

    def finish_web(self, store, query, headers):
        """The last step of a sign-in begun at another address: the browser that began it comes back
        with the one-time code, and with the secret it kept, and is signed in here."""
        forget = self.cookie(HANDOFF_COOKIE, "", 0, "/v1/auth")
        session = store.session(query.get("code", [""])[0])
        if session is None or session["status"] != "handoff" or self.clock() - session["created"] > HANDOFF_SECONDS:
            return 302, Redirect("/board?signin=failed", [forget])
        store.remove_session(session["id"])
        secret = self.cookies_of(headers or {}).get(HANDOFF_COOKIE, "")
        if not secret or not hmac.compare_digest(hashlib.sha256(secret.encode()).hexdigest().encode(), (session["confirm"] or "").encode()):
            return 302, Redirect("/board?signin=failed", [forget])
        if store.install(session["account"]) is None:
            return 302, Redirect("/board?signin=failed", [forget])
        store.purge_web_sessions(before=self.clock() - WEB_SESSION_SECONDS)
        token = secrets.token_urlsafe(32)
        store.add_web_session(hashlib.sha256(token.encode()).hexdigest(), session["account"], self.clock())
        return 302, Redirect("/board?signin=done", [forget, self.cookie(WEB_COOKIE, token, WEB_SESSION_SECONDS)])

    def web_callback(self, store, provider, name, session, query, headers):
        forget = self.cookie(SIGNIN_COOKIE, "", 0, "/v1/auth")
        store.remove_session(session["id"])
        # Where the person began, when that was another of this site's addresses, and the hash they left.
        back, _, bind = (session.get("code") or "").partition(" ")
        if back not in self.also_at:
            back = ""
        # The browser that comes back must be the one that left: a link made by someone else carries no cookie.
        mine = self.cookies_of(headers).get(SIGNIN_COOKIE, "")
        code = query.get("code", [""])[0]
        if not code or not hmac.compare_digest(mine.encode(), session["token"].encode()):
            return 302, Redirect(back + "/board?signin=failed", [forget])
        try:
            identity = getattr(provider, "identity", None)
            account = identity(code, self.redirect_uri(name))[0] if identity else provider.account(code, self.redirect_uri(name))
        except SignInError as error:
            print(f"flurry-boards: {name} web sign-in failed: {error}", flush=True)
            return 302, Redirect(back + "/board?signin=failed", [forget])
        install = store.install_of_account(account)
        if install is None:
            return 302, Redirect(back + "/board?signin=new", [forget])
        if back:
            # Signed in, but the cookie belongs at the address they began at. A one-time code goes
            # there, good for a minute, and only the browser holding the secret can use it.
            handoff = {"id": secrets.token_urlsafe(32), "token": secrets.token_hex(16), "provider": name, "code": "",
                       "status": "handoff", "account": install["id"], "confirm": bind, "created": self.clock()}
            store.add_session(handoff)
            return 302, Redirect(back + "/v1/auth/web/finish?" + urlencode({"code": handoff["id"]}), [forget])
        store.purge_web_sessions(before=self.clock() - WEB_SESSION_SECONDS)
        token = secrets.token_urlsafe(32)
        store.add_web_session(hashlib.sha256(token.encode()).hexdigest(), install["id"], self.clock())
        return 302, Redirect("/board?signin=done", [forget, self.cookie(WEB_COOKIE, token, WEB_SESSION_SECONDS)])

    def web_caller(self, store, headers):
        """The person signed in on the website, or None."""
        token = self.cookies_of(headers).get(WEB_COOKIE, "")
        if not token:
            return None
        key = hashlib.sha256(token.encode()).hexdigest()
        found = store.web_session(key)
        if found is None or self.clock() - found["created"] > WEB_SESSION_SECONDS:
            return None
        return store.install(found["install"])

    def hit(self, store, body):
        """Counts one page view, visit or click on the website. What is kept is a number for the
        day, the page and the thing pressed: no address, no cookie, nothing about who."""
        if not isinstance(body, dict) or set(body) != {"page", "event"}:
            raise ApiError(400, "body must be {\"page\": ..., \"event\": ...}")
        page, event = body["page"], body["event"]
        if page not in HIT_PAGES or not isinstance(event, str) or not HIT_EVENT.fullmatch(event):
            raise ApiError(400, "not a page or an event of this site")
        day = datetime.datetime.fromtimestamp(self.clock(), datetime.timezone.utc).date().isoformat()
        store.add_hit(day, page, event, MAX_HIT_KINDS_PER_DAY)
        return 200, {}

    def analytics(self, store, caller, query):
        """The counts, for the people who run the site and nobody else."""
        if caller is None:
            raise ApiError(401, "sign in on the Board page first")
        if caller["handle"].lower() not in self.owners:
            raise ApiError(403, "this page is for the people who run the site")
        try:
            days = min(max(int(query.get("days", ["14"])[0]), 1), 90)
        except ValueError:
            raise ApiError(400, "days must be a number")
        today = datetime.datetime.fromtimestamp(self.clock(), datetime.timezone.utc).date()
        since = (today - datetime.timedelta(days=days - 1)).isoformat()
        # Sign-ups are counted over all time, by day: how many, and how many of those days are guesses.
        by_day, unknown = {}, 0
        for person in store.signups():
            if person["day"] is None:
                unknown += 1
                continue
            entry = by_day.setdefault(person["day"], {"day": person["day"], "n": 0, "guessed": 0})
            entry["n"] += 1
            entry["guessed"] += 1 if person["guessed"] else 0
        signups = {"total": unknown + sum(e["n"] for e in by_day.values()), "unknown": unknown,
                   "by_day": [by_day[day] for day in sorted(by_day)]}
        return 200, {"since": since, "until": today.isoformat(), "hits": store.hits(since), "signups": signups}

    def today(self):
        """Today's date in UTC, as the day a sign-up is counted under."""
        return datetime.datetime.fromtimestamp(self.clock(), datetime.timezone.utc).date().isoformat()

    def web(self, store, method, segments, query, headers):
        caller = self.web_caller(store, headers)
        if segments == ["analytics"] and method == "GET":
            return self.analytics(store, caller, query)
        if segments == ["me"] and method == "GET":
            providers = [name for name in ("github", "google") if name in self.providers and self.public_url]
            if caller is None:
                return 200, {"signed_in": False, "providers": providers}
            return 200, {"signed_in": True, "handle": caller["handle"], "boards": store.boards_of(caller["id"])}
        if segments == ["signout"] and method == "POST":
            token = self.cookies_of(headers).get(WEB_COOKIE, "")
            if token:
                store.remove_web_session(hashlib.sha256(token.encode()).hexdigest())
            return 303, Redirect("/board", [self.cookie(WEB_COOKIE, "", 0)])
        if len(segments) == 2 and segments[0] == "boards" and method == "GET":
            if caller is None:
                raise ApiError(401, "sign in to see this board")
            return self.read_board(store, caller, segments[1], query, full=True)
        if len(segments) == 2 and segments[0] == "stats" and method == "GET":
            # The Stats page for a board the person is on: the same totals and awards as the global
            # page, over that board's people alone. Members only, like its ranking.
            if caller is None:
                raise ApiError(401, "sign in to see these stats")
            board = self.board(store, segments[1])
            role = store.role(board["code"], caller["id"])
            if role is None:
                raise ApiError(403, "only members may read a board's stats")
            if role == "pending":
                raise ApiError(403, "an admin of " + board["name"] + " has not let you in yet")
            return 200, stats_view(store, board, query.get("week", [current_week()])[0])
        raise ApiError(404, "no such endpoint")

    def callback(self, store, name, query, headers=None):
        provider = self.provider(name)
        session = store.session(query.get("state", [""])[0])
        if session is not None and session["status"] == "web" and session["provider"] == name:
            if self.clock() - session["created"] > SESSION_SECONDS:
                return 302, Redirect("/board?signin=failed", [self.cookie(SIGNIN_COOKIE, "", 0, "/v1/auth")])
            return self.web_callback(store, provider, name, session, query, headers or {})
        if session is None or session["provider"] != name or self.clock() - session["created"] > SESSION_SECONDS:
            return 410, Page("This sign-in has expired", "<p>Start again from Flurry on your Mac.</p>")
        if session["status"] != "pending":
            return 409, Page("This sign-in was already used", "<p>Start again from Flurry on your Mac.</p>")
        code = query.get("code", [""])[0]
        if not code:
            return 400, Page("Sign-in was cancelled", f"<p>{html.escape(provider.title)} did not sign you in. You can close this tab and try again from Flurry.</p>")
        try:
            identity = getattr(provider, "identity", None)
            account, picture = identity(code, self.redirect_uri(name)) if identity else (provider.account(code, self.redirect_uri(name)), None)
        except SignInError as error:
            print(f"flurry-boards: {name} sign-in failed: {error}", flush=True)
            return 502, Page("Sign-in did not work", f"<p>{html.escape(provider.title)} could not confirm who you are. Try again from Flurry.</p>")
        confirm = secrets.token_hex(24)
        store.update_session(session["id"], status="authorized", account=account, confirm=confirm, picture=picture)
        return 200, Page("Is this your Mac?", (
            "<p>Flurry on your Mac is showing a code. Continue only if it is this one:</p>"
            f"<div class=\"code\">{html.escape(session['code'])}</div>"
            f"<form method=\"post\" action=\"/v1/auth/sessions/{html.escape(session['id'])}/confirm\">"
            f"<input type=\"hidden\" name=\"confirm\" value=\"{confirm}\">"
            "<button type=\"submit\">Yes, continue</button></form>"
            "<p>If you did not start this from Flurry, close this tab.</p>"
        ))

    def confirm(self, store, session, body):
        try:
            given = parse_qs(body.decode("utf-8")).get("confirm", [""])[0]
        except UnicodeDecodeError:
            given = ""
        if session["status"] != "authorized" or not hmac.compare_digest(given.encode(), (session["confirm"] or "").encode()):
            return 400, Page("That did not work", "<p>Start again from Flurry on your Mac.</p>")
        store.update_session(session["id"], status="confirmed", confirm=None)
        return 200, Page("You are signed in", "<p>Go back to Flurry. You can close this tab.</p>")

    def poll(self, store, session):
        if session["status"] != "confirmed":
            return 200, {"status": "pending"}
        install = store.install_of_account(session["account"])
        if install is None:
            return 200, {"status": "needs_handle"}
        # Signed in before, on this Mac or another. The credentials are made anew, so the copy
        # on a Mac this person no longer uses stops working.
        secret = secrets.token_hex(32)
        store.set_secret(install["id"], secret)
        if session.get("picture"):
            store.set_picture(install["id"], session["picture"])
        store.remove_session(session["id"])
        return 200, {"status": "signed_in", "install_id": install["id"], "secret": secret, "handle": install["handle"]}

    def register_account(self, store, session, body):
        if session["status"] != "confirmed":
            raise ApiError(409, "finish signing in in the browser first")
        if not isinstance(body, dict) or set(body) != {"handle"} or not isinstance(body["handle"], str):
            raise ApiError(400, "body must be {\"handle\": \"...\"}")
        handle = body["handle"]
        if not HANDLE.fullmatch(handle):
            raise ApiError(400, "a handle name is 3 to 24 of A-Z a-z 0-9 _ -")
        if store.install_of_account(session["account"]):
            raise ApiError(409, "this account already has a handle name")
        install_id, secret = secrets.token_hex(16), secrets.token_hex(32)
        if not store.add_install(install_id, handle, secret, account=session["account"], created=self.today()):
            raise ApiError(409, "that handle name is taken")
        if session.get("picture"):
            store.set_picture(install_id, session["picture"])
        # Signing in is how a person says they want to be on the global board.
        store.add_member(GLOBAL_BOARD, install_id)
        store.remove_session(session["id"])
        return 201, {"status": "signed_in", "install_id": install_id, "secret": secret, "handle": handle}

    # -- installs

    def register(self, store, body):
        if not isinstance(body, dict) or set(body) != {"handle"} or not isinstance(body["handle"], str):
            raise ApiError(400, "body must be {\"handle\": \"...\"}")
        handle = body["handle"]
        if not HANDLE.fullmatch(handle):
            raise ApiError(400, "a handle name is 3 to 24 of A-Z a-z 0-9 _ -")
        install_id, secret = secrets.token_hex(16), secrets.token_hex(32)
        if not store.add_install(install_id, handle, secret, created=self.today()):
            raise ApiError(409, "that handle name is taken")
        return 201, {"install_id": install_id, "secret": secret}

    def avatar(self, store, handle):
        member = store.install_of_handle(handle) if HANDLE.fullmatch(handle) else None
        on_board = member is not None and any(b["code"] == GLOBAL_BOARD for b in store.boards_of(member["id"]))
        address = picture_address(member) if on_board else None
        found = self.fetch_image(address) if address else None
        if found is None:
            raise ApiError(404, "no picture")
        return 200, Image(*found)

    def me(self, store, caller):
        boards = store.boards_of(caller["id"])
        for board in boards:
            # An admin is told how many people are waiting to be let in.
            if board["org"] and board["role"] == "admin":
                board["pending"] = sum(1 for m in store.roster(board["code"]) if m["role"] == "pending")
        return 200, {"handle": caller["handle"], "hidden": caller["hidden"], "picture": not caller["picture_off"], "boards": boards}

    def set_hidden(self, store, caller, body):
        # The same request switches the profile picture on the board on or off.
        if isinstance(body, dict) and set(body) == {"picture"} and isinstance(body["picture"], bool):
            store.set_picture_off(caller["id"], not body["picture"])
            return 200, {"picture": body["picture"]}
        if not isinstance(body, dict) or set(body) != {"hidden"} or not isinstance(body["hidden"], bool):
            raise ApiError(400, "body must be {\"hidden\": true or false}")
        store.set_hidden(caller["id"], body["hidden"])
        return 200, {"hidden": body["hidden"]}

    def delete_me(self, store, caller):
        boards = [b["code"] for b in store.boards_of(caller["id"])]
        store.delete_days(caller["id"])
        store.remove_memberships(caller["id"])
        store.purge_web_sessions(install_id=caller["id"])
        store.remove_install(caller["id"])
        for code in boards:
            self.drop_if_empty(store, code)
            self.ensure_admin(store, code)
        return 200, {"deleted": True}

    # -- boards

    def board(self, store, code):
        board = store.board(code.lower())
        if board is None:
            raise ApiError(404, "no board has that code")
        return board

    def drop_if_empty(self, store, code):
        """A board nobody is on any more is removed. The global board always stays."""
        if code != GLOBAL_BOARD and not store.board_has_members(code):
            store.remove_board(code)

    def create_board(self, store, caller, body):
        if not isinstance(body, dict) or set(body) != {"name"} or not isinstance(body["name"], str):
            raise ApiError(400, "body must be {\"name\": \"...\"}")
        name = " ".join(body["name"].split())
        if not 1 <= len(name) <= 40 or not name.isprintable():
            raise ApiError(400, "a board name is 1 to 40 printable characters")
        while True:
            code = "".join(secrets.choice(CODE_ALPHABET) for _ in range(CODE_LENGTH))
            if store.add_board(code, name):
                break
        # The creator is a member like any other: nothing records who made the board.
        store.add_member(code, caller["id"])
        return 201, {"code": code}

    def has_room_for_org(self, store, member, code=None):
        """A person can be in MAX_OWN_ORGS organisations, those they are waiting to be let into
        included. The one named by `code` does not count: they may already be in it."""
        return sum(1 for b in store.boards_of(member["id"]) if b["org"] and b["code"] != code) < MAX_OWN_ORGS

    def need_room_for_org(self, store, caller, code=None):
        if not self.has_room_for_org(store, caller, code):
            raise ApiError(409, "you are in %d organisations, the most one person can be in: leave one first" % MAX_OWN_ORGS)

    def ensure_admin(self, store, code):
        """An organisation always has an admin while anyone is in it. When the last one goes, the
        member whose handle name sorts first takes over; with no member, the first of those waiting."""
        board = store.board(code)
        if board is None or not board["org"]:
            return
        roster = sorted(store.roster(code), key=lambda m: m["handle"].lower())
        if not roster or any(m["role"] == "admin" for m in roster):
            return
        heir = next((m for m in roster if m["role"] == "member"), roster[0])
        store.set_role(code, heir["id"], "admin")

    def org_for_admin(self, store, caller, code):
        board = self.board(store, code)
        if not board["org"]:
            raise ApiError(404, "no organisation has that code")
        if store.role(board["code"], caller["id"]) != "admin":
            raise ApiError(403, "only an admin of " + board["name"] + " may do that")
        return board

    def org_members(self, store, caller, code):
        board = self.org_for_admin(store, caller, code)
        order = {"pending": 0, "admin": 1, "member": 2}
        roster = sorted(store.roster(board["code"]), key=lambda m: (order[m["role"]], m["handle"].lower()))
        return 200, {"code": board["code"], "name": board["name"],
                     "members": [{"handle": m["handle"], "role": m["role"]} for m in roster]}

    def org_change(self, store, caller, code, body):
        """What an admin does to the people of their organisation: `allow` lets in those waiting
        (`"handles": "all"` for every one of them), `remove` takes someone out, `admin` and
        `unadmin` give and take the admin role. Each handle is answered for separately."""
        board = self.org_for_admin(store, caller, code)
        if not isinstance(body, dict) or set(body) != {"action", "handles"} or body["action"] not in ORG_ACTIONS:
            raise ApiError(400, "body must be {\"action\": \"allow|remove|admin|unadmin\", \"handles\": [...]}")
        action, handles = body["action"], body["handles"]
        roster = store.roster(board["code"])
        if action == "add":
            return self.org_add(store, caller, board, roster, handles)
        if handles == "all" and action == "allow":
            # Everyone waiting; nobody waiting is an answer with nothing changed, not an error.
            handles = [m["handle"] for m in roster if m["role"] == "pending"]
        elif (not isinstance(handles, list) or not 0 < len(handles) <= MAX_ORG_HANDLES
                or not all(isinstance(h, str) and HANDLE.fullmatch(h) for h in handles)):
            raise ApiError(400, "handles must be a list of 1 to %d handle names, or \"all\" with allow" % MAX_ORG_HANDLES)
        by_handle = {m["handle"].lower(): m for m in roster}
        changed, skipped = [], []
        for handle in dict.fromkeys(h.lower() for h in handles):
            member = by_handle.get(handle)
            why = None
            if member is None:
                why = "is not in " + board["name"] + " and has not asked to join"
            elif action == "allow":
                why = None if member["role"] == "pending" else "is already in"
            elif member["id"] == caller["id"]:
                why = "is you: `flurry board org leave` takes you out" if action == "remove" else (
                    "is you, and already an admin" if action == "admin" else None)
            elif action == "admin":
                why = {"pending": "has not been let in yet: allow them first", "admin": "is already an admin"}.get(member["role"])
            elif action == "unadmin" and member["role"] != "admin":
                why = "is not an admin"
            if action == "unadmin" and why is None and sum(1 for m in roster if m["role"] == "admin") < 2:
                why = "is the only admin: make someone else an admin first"
            if why is not None:
                skipped.append({"handle": member["handle"] if member else handle, "why": why})
                continue
            if action == "remove":
                store.remove_member(board["code"], member["id"])
                # Off every board, nothing this person sent has a reason to stay.
                if not store.on_any_board(member["id"]):
                    store.delete_days(member["id"])
                roster = [m for m in roster if m["id"] != member["id"]]
            else:
                member["role"] = {"allow": "member", "admin": "admin", "unadmin": "member"}[action]
                store.set_role(board["code"], member["id"], member["role"])
            changed.append(member["handle"])
        return 200, {"action": action, "changed": changed, "skipped": skipped}

    def org_add(self, store, caller, board, roster, handles):
        """Puts people into the organisation who have not asked: for those who run the server only.
        `"handles": "all"` is everyone signed in. Someone already in as many as a person can be is skipped."""
        if caller["handle"].lower() not in self.owners:
            raise ApiError(403, "only the people who run this server may add someone who has not asked to join")
        if handles == "all":
            handles = store.handles()
        elif (not isinstance(handles, list) or not handles
                or not all(isinstance(h, str) and HANDLE.fullmatch(h) for h in handles)):
            raise ApiError(400, "handles must be a list of handle names, or \"all\"")
        roles = {m["handle"].lower(): m["role"] for m in roster}
        changed, skipped = [], []
        for handle in dict.fromkeys(h.lower() for h in handles):
            member = store.install_of_handle(handle)
            if member is None:
                skipped.append({"handle": handle, "why": "is not signed in to this server"})
            elif roles.get(handle) in ("member", "admin"):
                skipped.append({"handle": member["handle"], "why": "is already in"})
            elif not self.has_room_for_org(store, member, board["code"]):
                skipped.append({"handle": member["handle"], "why": "is in %d organisations already, the most one person can be in" % MAX_OWN_ORGS})
            else:
                store.add_member(board["code"], member["id"])
                store.set_role(board["code"], member["id"], None)
                changed.append(member["handle"])
        return 200, {"action": "add", "changed": changed, "skipped": skipped}

    def create_org(self, store, caller, body):
        """An organisation is a board anyone signed in can see in the list and join. Its name is public."""
        if not isinstance(body, dict) or set(body) != {"name"} or not isinstance(body["name"], str):
            raise ApiError(400, "body must be {\"name\": \"...\"}")
        name = " ".join(body["name"].split())
        if not ORG_NAME.fullmatch(name):
            raise ApiError(400, "an organisation name is 2 to 32 letters, digits, spaces or & . - ', starting with a letter or digit")
        key = name.casefold()
        self.need_room_for_org(store, caller)
        while True:
            code = "".join(secrets.choice(CODE_ALPHABET) for _ in range(CODE_LENGTH))
            if store.add_board(code, name, org_key=key):
                break
        # Whoever starts an organisation is its first admin.
        store.add_member(code, caller["id"], "admin")
        return 201, {"code": code, "name": name}

    def join(self, store, caller, code):
        board = self.board(store, code)
        if board["org"]:
            self.need_room_for_org(store, caller, board["code"])
            # Asking is all a person can do themselves: an admin lets them in.
            store.add_member(board["code"], caller["id"], "pending")
            self.ensure_admin(store, board["code"])
        else:
            store.add_member(board["code"], caller["id"])
        return 200, dict(board, role=store.role(board["code"], caller["id"]))

    def leave(self, store, caller, code):
        board = self.board(store, code)
        if not store.is_member(board["code"], caller["id"]):
            raise ApiError(403, "you are not on that board")
        store.remove_member(board["code"], caller["id"])
        self.drop_if_empty(store, board["code"])
        self.ensure_admin(store, board["code"])
        # Off every board, nothing this person sent has a reason to stay.
        days_deleted = not store.on_any_board(caller["id"])
        if days_deleted:
            store.delete_days(caller["id"])
        return 200, {"left": board["code"], "days_deleted": days_deleted}

    def view(self, store, caller, board, query, full=False):
        # One period: `day=yyyy-mm-dd`, `month=yyyy-mm`, or `week=yyyy-Www|all` (this week when none is given).
        week = (query.get("day") or query.get("month") or query.get("week") or [current_week()])[0]
        mode = query.get("mode", ["all"])[0]
        metric = query.get("metric", ["speed"])[0]
        if mode != "all" and mode not in MODES:
            raise ApiError(400, "mode must be all or one of " + ", ".join(MODES))
        if metric not in METRICS:
            raise ApiError(400, "metric must be one of " + ", ".join(METRICS))
        return board_view(store, caller, board, week, mode, metric, full)

    def read_board(self, store, caller, code, query, full=False):
        board = self.board(store, code)
        if not store.is_member(board["code"], caller["id"]):
            raise ApiError(403, "only members may read a board")
        if store.role(board["code"], caller["id"]) == "pending":
            raise ApiError(403, "an admin of " + board["name"] + " has not let you in yet")
        return 200, self.view(store, caller, board, query, full)

    # -- days

    def snapshot(self, store, board, week):
        """The board's rankings for the week, from memory when they were worked out in the last
        SNAPSHOT_SECONDS, otherwise worked out now and kept."""
        key, now = (board["code"], week), self.clock()
        kept = self.snapshots.get(key)
        if kept is not None and 0 <= now - kept[0] < SNAPSHOT_SECONDS:
            return kept[1]
        made = board_snapshot(store, board, week)
        if len(self.snapshots) >= MAX_SNAPSHOTS:
            self.snapshots.pop(min(self.snapshots, key=lambda k: self.snapshots[k][0]))
        self.snapshots[key] = (now, made)
        return made

    def forget_snapshots(self, store, install_id):
        """After someone's days or boards change, the rankings kept for their boards are stale."""
        codes = {b["code"] for b in store.boards_of(install_id)}
        for key in [k for k in self.snapshots if k[0] in codes and len(self.snapshots[k][1]["members"]) <= SMALL_BOARD]:
            del self.snapshots[key]

    def ranks(self, store, caller, query):
        """Everything `flurry-sync ranks` shows, in one answer: every board the caller is on, each
        with this week's and the all-time rankings. One request in place of about fifty a board."""
        week = query.get("week", [current_week()])[0]
        if not WEEK.fullmatch(week):
            raise ApiError(400, "week must be yyyy-Www")
        boards = store.boards_of(caller["id"])
        for board in boards:
            if board["org"] and board["role"] == "admin":
                board["pending"] = sum(1 for m in store.roster(board["code"]) if m["role"] == "pending")
            # An organisation that has not let the caller in yet has no ranking for them to read.
            board["views"] = [] if board["role"] == "pending" else snapshot_views(self.snapshot(store, board, week), board, caller)
        return 200, {"handle": caller["handle"], "hidden": caller["hidden"], "week": week, "boards": boards}

    def put_days(self, store, caller, body):
        """Several days in one request: `{"days": {"yyyy-mm-dd": <a day's body>, ...}}`. Each is
        checked and answered for separately, so one bad day does not hold back the others."""
        if not isinstance(body, dict) or set(body) != {"days"} or not isinstance(body["days"], dict) or not body["days"]:
            raise ApiError(400, "body must be {\"days\": {\"yyyy-mm-dd\": {...}}}")
        if len(body["days"]) > MAX_DAYS_PER_REQUEST:
            raise ApiError(400, f"at most {MAX_DAYS_PER_REQUEST} days in one request")
        if not store.on_any_board(caller["id"]):
            raise ApiError(409, "join a board before sending days")
        results = {}
        for day_text in sorted(body["days"]):
            try:
                results[day_text] = self.put_day(store, caller, day_text, body["days"][day_text])[1]
            except ApiError as error:
                if error.status != 400:
                    raise
                results[day_text] = {"day": day_text, "error": error.message}
        return 200, {"results": results}

    def put_day(self, store, caller, day_text, body):
        day = parse_day(day_text)
        # A day ahead of the server's date is allowed for clients east of it, and no further.
        today = datetime.datetime.fromtimestamp(self.clock(), datetime.timezone.utc).date()
        if day > today + datetime.timedelta(days=1):
            raise ApiError(400, "day is in the future")
        modes, goal_met, voice = validate_day(body)
        # Nothing is published until the person is on a board.
        if not store.on_any_board(caller["id"]):
            raise ApiError(409, "join a board before sending days")
        reason = plausibility(modes)
        store.put_day(caller["id"], day_text, goal_met, reason, modes, voice)
        self.forget_snapshots(store, caller["id"])
        return 200, {"day": day_text, "ranked": reason is None, "reason": reason}


def reject_constant(text):
    raise ValueError(f"{text} is not allowed")


def parse_json(body):
    try:
        # NaN and Infinity are not JSON; Python reads them unless told not to.
        return json.loads(body.decode("utf-8"), parse_constant=reject_constant)
    except (ValueError, UnicodeDecodeError):
        raise ApiError(400, "body is not JSON")


PUBLIC_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "public")
PAGE_PATH = os.path.join(PUBLIC_DIR, "index.html")
# The pages served from a path of their own, by that path.
PAGES = {
    "/": PAGE_PATH,
    "/board": os.path.join(PUBLIC_DIR, "board.html"),
    "/stats": os.path.join(PUBLIC_DIR, "stats.html"), "/stats.html": os.path.join(PUBLIC_DIR, "stats.html"),
    "/privacy": os.path.join(PUBLIC_DIR, "privacy.html"),
    "/guide": os.path.join(PUBLIC_DIR, "guide.html"),
    "/help/permission": os.path.join(PUBLIC_DIR, "help-permission.html"),
    "/analytics": os.path.join(PUBLIC_DIR, "analytics.html"),
}
# Files served as they are, by path. The favicon is the app icon.
ASSETS = {"/favicon.svg": (os.path.join(PUBLIC_DIR, "favicon.svg"), "image/svg+xml"),
          # The picture a link to the site shows in a chat or a post.
          "/og.png": (os.path.join(PUBLIC_DIR, "og.png"), "image/png")}
# The site's one stylesheet and its scripts, by exact path and nothing else. They are checked on
# every load, like the pages, so a change shows at once.
SITE_FILES = {
    f"/{name}": (os.path.join(PUBLIC_DIR, name), kind)
    for name, kind in (
        ("site.css", "text/css; charset=utf-8"),
        ("site.js", "text/javascript; charset=utf-8"), ("theme.js", "text/javascript; charset=utf-8"),
        ("intro.js", "text/javascript; charset=utf-8"),
        ("home.js", "text/javascript; charset=utf-8"), ("board.js", "text/javascript; charset=utf-8"),
        ("stats.js", "text/javascript; charset=utf-8"), ("analytics.js", "text/javascript; charset=utf-8"),
    )
}
FONT_DIR = os.path.join(os.path.dirname(os.path.abspath(__file__)), "public", "fonts")
# Only plain lowercase names: no slashes, dots or traversal can match.
FONT_PATH = re.compile(r"^/fonts/([a-z0-9-]+\.woff2)$")
# The public board changes when someone's day arrives; a minute's wait is the price of not asking
# the database on every page view.
PUBLIC_CACHE = "public, max-age=30, s-maxage=60"


def is_public(target):
    return urlsplit(target).path.rstrip("/") in (f"/v1/public/{GLOBAL_BOARD}", "/v1/public/stats")


def make_handler(service, serve_page=True):
    """`serve_page` is for running on one machine; on Vercel the page is a static file."""

    class Handler(BaseHTTPRequestHandler):
        protocol_version = "HTTP/1.1"
        server_version = "flurry-boards"

        def send(self, status, data, content_type, cache):
            self.send_response(status)
            self.send_header("Content-Type", content_type)
            self.send_header("Content-Length", str(len(data)))
            self.send_header("Cache-Control", cache)
            self.send_header("X-Content-Type-Options", "nosniff")
            self.send_header("X-Frame-Options", "DENY")
            self.send_header("Referrer-Policy", "no-referrer")
            self.end_headers()
            self.wfile.write(data)

        def respond(self, status, payload, cache="no-store"):
            if isinstance(payload, Redirect):
                self.send_response(status)
                self.send_header("Location", payload.url)
                for cookie in payload.cookies:
                    self.send_header("Set-Cookie", cookie)
                self.send_header("Content-Length", "0")
                self.send_header("Cache-Control", "no-store")
                self.end_headers()
            elif isinstance(payload, Page):
                self.send(status, payload.html.encode(), "text/html; charset=utf-8", "no-store")
            elif isinstance(payload, Image):
                self.send(status, payload.data, payload.kind, PICTURE_CACHE)
            else:
                self.send(status, json.dumps(payload, separators=(",", ":")).encode(), "application/json", cache)

        def serve(self):
            length = self.headers.get("Content-Length", "0")
            if not length.isdigit():
                self.close_connection = True
                return self.respond(400, {"error": "bad Content-Length"})
            if int(length) >= MAX_BODY_BYTES:
                # The body is not read, so the connection cannot be reused.
                self.close_connection = True
                return self.respond(413, {"error": "body must be under 48 KB"})
            body = self.rfile.read(int(length)) if int(length) else b""
            page_path = PAGES.get(urlsplit(self.path).path) if serve_page and self.command == "GET" else None
            if page_path:
                with open(page_path, "rb") as page:
                    return self.send(200, page.read(), "text/html; charset=utf-8", "no-cache")
            site_file = SITE_FILES.get(urlsplit(self.path).path) if serve_page and self.command == "GET" else None
            if site_file:
                with open(site_file[0], "rb") as data:
                    return self.send(200, data.read(), site_file[1], "no-cache")
            asset = ASSETS.get(urlsplit(self.path).path) if serve_page and self.command == "GET" else None
            if asset:
                with open(asset[0], "rb") as data:
                    return self.send(200, data.read(), asset[1], "public, max-age=86400")
            font = FONT_PATH.match(urlsplit(self.path).path) if serve_page and self.command == "GET" else None
            if font and os.path.isfile(os.path.join(FONT_DIR, font.group(1))):
                with open(os.path.join(FONT_DIR, font.group(1)), "rb") as data:
                    return self.send(200, data.read(), "font/woff2", "public, max-age=31536000, immutable")
            try:
                status, payload = service.handle(self.command, self.path, self.headers, body)
            except Exception:
                # The cause goes to the server's own log; the caller learns only that it failed.
                self.log_error("unhandled error serving %s %s", self.command, urlsplit(self.path).path)
                traceback.print_exc()
                status, payload = 500, {"error": "the server failed"}
            self.respond(status, payload, PUBLIC_CACHE if status == 200 and is_public(self.path) else "no-store")

        do_GET = do_POST = do_PUT = do_DELETE = serve

    return Handler


def main():
    parser = argparse.ArgumentParser(description="Flurry leaderboard service")
    parser.add_argument(
        "--db", default=os.environ.get("FLURRY_BOARDS_DB"),
        help="SQLite file to keep the boards in, or a mongodb:// address (default: $FLURRY_BOARDS_DB)",
    )
    parser.add_argument("--port", type=int, default=8787)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument(
        "--public-url", default=os.environ.get("FLURRY_PUBLIC_URL", ""),
        help="this service's address as browsers reach it; with GITHUB_CLIENT_ID/SECRET or"
             " GOOGLE_CLIENT_ID/SECRET set, turns on signing in (default: $FLURRY_PUBLIC_URL)",
    )
    args = parser.parse_args()
    if not args.db:
        parser.error("give --db, or set FLURRY_BOARDS_DB")
    service = Service(args.db, providers=providers_from(os.environ), public_url=args.public_url)
    server = ThreadingHTTPServer((args.host, args.port), make_handler(service))
    print(f"flurry-boards listening on http://{args.host}:{server.server_address[1]}", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
