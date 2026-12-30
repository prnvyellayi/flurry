"""Tests for the leaderboard service. Run: python3 -m unittest discover -s server/tests"""

import http.client
import json
import os
import sys
import tempfile
import threading
import unittest
import uuid
from http.server import ThreadingHTTPServer

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
import flurry_boards as kb  # noqa: E402

# Thursday of ISO week 2026-W50 (Monday 7 December to Sunday 13 December), at noon UTC.
NOW = 1796904000
WEEK = "2026-W50"


def mode(net=60.0, accuracy=0.95, minutes=70.0, words=900, median=62.0, bursts=40, rhythm=0.45):
    return {
        "net_wpm": net, "accuracy": accuracy, "active_minutes": minutes, "clean_words": words,
        "median_burst_wpm": median, "burst_count": bursts, "rhythm": rhythm,
    }


class Client:
    """Signs requests the way an install does and hands them to the service."""

    def __init__(self, service, install_id, secret):
        self.service, self.install_id, self.secret = service, install_id, secret

    def call(self, method, path, body=None, timestamp=None, signature=None):
        data = b"" if body is None else json.dumps(body).encode()
        timestamp = str(int(self.service.clock()) if timestamp is None else timestamp)
        headers = {
            "X-Flurry-Install": self.install_id,
            "X-Flurry-Timestamp": timestamp,
            "X-Flurry-Signature": signature or kb.sign(self.secret, method, path, timestamp, data),
        }
        return self.service.handle(method, path, headers, data)


# Set FLURRY_TEST_MONGO to a mongodb:// address to run every test against MongoDB as well as it
# runs against SQLite. Each test gets a database of its own, dropped afterwards.
MONGO = os.environ.get("FLURRY_TEST_MONGO")


class BoardsTestCase(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.now = NOW
        if MONGO:
            self.database = "flurry_test_" + uuid.uuid4().hex
            os.environ["FLURRY_MONGO_DB"] = self.database
            self.address = MONGO
        else:
            self.address = os.path.join(self.directory.name, "boards.sqlite")
        self.service = kb.Service(self.address, clock=lambda: self.now)

    def tearDown(self):
        if MONGO:
            self.service.shared.client.drop_database(self.database)
            self.service.shared.client.close()
        self.directory.cleanup()

    def rows(self, table):
        store = self.service.open()
        try:
            return store.count(table)
        finally:
            store.close()

    def register(self, handle):
        status, body = self.service.handle("POST", "/v1/installs", {}, json.dumps({"handle": handle}).encode())
        self.assertEqual(status, 201, body)
        return Client(self.service, body["install_id"], body["secret"])

    def ok(self, result, status=200):
        self.assertEqual(result[0], status, result[1])
        return result[1]

    def refused(self, result, status):
        self.assertEqual(result[0], status, result[1])
        self.assertIn("error", result[1])
        return result[1]["error"]

    def member(self, handle, board="global"):
        client = self.register(handle)
        self.ok(client.call("POST", f"/v1/boards/{board}/join"))
        return client

    def put(self, client, day, goal_met=True, **modes):
        return client.call("PUT", f"/v1/days/{day}", {"modes": modes or {"prose": mode()}, "goal_met": goal_met})

    def view(self, client, board="global", week=WEEK, mode="all", metric="speed"):
        return self.ok(client.call("GET", f"/v1/boards/{board}?week={week}&mode={mode}&metric={metric}"))


class Installs(BoardsTestCase):
    def test_register_returns_credentials(self):
        status, body = self.service.handle("POST", "/v1/installs", {}, b'{"handle":"ada_1"}')
        self.assertEqual(status, 201)
        self.assertEqual(set(body), {"install_id", "secret"})

    def test_handle_rules(self):
        for handle in ["ab", "a" * 25, "has space", "dot.dot", "émile", "", "a@b.co"]:
            status, _ = self.service.handle("POST", "/v1/installs", {}, json.dumps({"handle": handle}).encode())
            self.assertEqual(status, 400, handle)
        for handle in ["abc", "A-b_9", "x" * 24]:
            self.register(handle)

    def test_handles_are_unique_whatever_the_case(self):
        self.register("Ada")
        status, _ = self.service.handle("POST", "/v1/installs", {}, b'{"handle":"aDA"}')
        self.assertEqual(status, 409)

    def test_extra_fields_are_refused(self):
        status, _ = self.service.handle("POST", "/v1/installs", {}, b'{"handle":"ada","email":"a@b.co"}')
        self.assertEqual(status, 400)


class Signing(BoardsTestCase):
    def test_signed_request_is_accepted(self):
        self.ok(self.register("ada").call("GET", "/v1/me"))

    def test_bad_signature_is_refused(self):
        ada = self.register("ada")
        self.refused(ada.call("GET", "/v1/me", signature="0" * 64), 401)

    def test_signature_from_another_install_is_refused(self):
        ada, bob = self.register("ada"), self.register("bob")
        forged = Client(self.service, ada.install_id, bob.secret)
        self.refused(forged.call("GET", "/v1/me"), 401)

    def test_signature_covers_method_path_and_body(self):
        ada = self.member("ada")
        timestamp = str(self.now)
        signature = kb.sign(ada.secret, "PUT", "/v1/me", timestamp, b'{"hidden":false}')
        headers = {"X-Flurry-Install": ada.install_id, "X-Flurry-Timestamp": timestamp, "X-Flurry-Signature": signature}
        self.assertEqual(self.service.handle("PUT", "/v1/me", headers, b'{"hidden":false}')[0], 200)
        self.assertEqual(self.service.handle("PUT", "/v1/me", headers, b'{"hidden":true}')[0], 401)
        self.assertEqual(self.service.handle("DELETE", "/v1/me", headers, b'{"hidden":false}')[0], 401)
        self.assertEqual(self.service.handle("PUT", "/v1/me?x=1", headers, b'{"hidden":false}')[0], 401)

    def test_stale_and_future_timestamps_are_refused(self):
        ada = self.register("ada")
        self.ok(ada.call("GET", "/v1/me", timestamp=self.now - 299))
        self.ok(ada.call("GET", "/v1/me", timestamp=self.now + 299))
        self.refused(ada.call("GET", "/v1/me", timestamp=self.now - 301), 401)
        self.refused(ada.call("GET", "/v1/me", timestamp=self.now + 301), 401)

    def test_missing_headers_and_unknown_install_are_refused(self):
        self.assertEqual(self.service.handle("GET", "/v1/me", {}, b"")[0], 401)
        ghost = Client(self.service, "f" * 32, "0" * 64)
        self.refused(ghost.call("GET", "/v1/me"), 401)

    def test_signatures_are_compared_in_constant_time(self):
        calls = []
        original = kb.hmac.compare_digest
        kb.hmac.compare_digest = lambda a, b: calls.append(1) or original(a, b)
        try:
            self.register("ada").call("GET", "/v1/me", signature="0" * 64)
        finally:
            kb.hmac.compare_digest = original
        self.assertEqual(len(calls), 1)


class Boards(BoardsTestCase):
    def test_global_board_always_exists(self):
        ada = self.register("ada")
        self.assertEqual(self.ok(ada.call("POST", "/v1/boards/global/join"))["code"], "global")

    def test_create_joins_the_creator_with_an_eight_character_code(self):
        ada = self.register("ada")
        code = self.ok(ada.call("POST", "/v1/boards", {"name": "  Friday   typists "}), 201)["code"]
        self.assertEqual(len(code), 8)
        me = self.ok(ada.call("GET", "/v1/me"))
        self.assertEqual(me["boards"], [{"code": code, "name": "Friday typists", "org": False, "role": "member"}])

    def test_board_names_are_checked(self):
        ada = self.register("ada")
        for name in ["", "   ", "x" * 41, "bell\u0007"]:
            self.refused(ada.call("POST", "/v1/boards", {"name": name}), 400)

    def test_only_members_may_read(self):
        ada, bob = self.register("ada"), self.register("bob")
        code = self.ok(ada.call("POST", "/v1/boards", {"name": "Team"}), 201)["code"]
        self.refused(bob.call("GET", f"/v1/boards/{code}?week={WEEK}"), 403)
        self.ok(bob.call("POST", f"/v1/boards/{code}/join"))
        self.ok(bob.call("GET", f"/v1/boards/{code}?week={WEEK}"))

    def test_unknown_board_is_not_found(self):
        ada = self.register("ada")
        self.refused(ada.call("GET", "/v1/boards/nosuchbd"), 404)
        self.refused(ada.call("POST", "/v1/boards/nosuchbd/join"), 404)

    def test_creator_has_no_extra_powers(self):
        """There is no endpoint to remove a member, rename or delete a board, or list members' days."""
        ada, bob = self.register("ada"), self.register("bob")
        code = self.ok(ada.call("POST", "/v1/boards", {"name": "Team"}), 201)["code"]
        self.ok(bob.call("POST", f"/v1/boards/{code}/join"))
        for method, path in [
            ("DELETE", f"/v1/boards/{code}"), ("PUT", f"/v1/boards/{code}"),
            ("DELETE", f"/v1/boards/{code}/members/bob"), ("GET", f"/v1/boards/{code}/members"),
            ("GET", "/v1/days/2026-12-08"), ("GET", "/v1/installs"), ("GET", "/v1/boards"),
        ]:
            self.refused(ada.call(method, path), 404)
        # The creator leaving changes nothing for the others.
        self.ok(ada.call("DELETE", f"/v1/boards/{code}/membership"))
        self.ok(bob.call("GET", f"/v1/boards/{code}?week={WEEK}"))

    def test_leaving_a_board_you_are_not_on_is_refused(self):
        ada = self.register("ada")
        self.refused(ada.call("DELETE", "/v1/boards/global/membership"), 403)

    def test_an_empty_board_is_removed_but_global_stays(self):
        ada = self.register("ada")
        code = self.ok(ada.call("POST", "/v1/boards", {"name": "Solo"}), 201)["code"]
        self.ok(ada.call("POST", "/v1/boards/global/join"))
        self.ok(ada.call("DELETE", f"/v1/boards/{code}/membership"))
        self.refused(ada.call("POST", f"/v1/boards/{code}/join"), 404)
        self.ok(ada.call("DELETE", "/v1/boards/global/membership"))
        self.ok(ada.call("POST", "/v1/boards/global/join"))


class Organisations(BoardsTestCase):
    def test_anyone_signed_in_sees_the_list_and_joins_one(self):
        ada, bob = self.register("ada"), self.register("bob")
        self.assertEqual(self.ok(ada.call("GET", "/v1/orgs"))["orgs"], [])
        made = self.ok(ada.call("POST", "/v1/orgs", {"name": "  Flam   Labs "}), 201)
        self.assertEqual(made["name"], "Flam Labs")
        self.assertEqual(self.ok(bob.call("GET", "/v1/orgs"))["orgs"], [{"code": made["code"], "name": "Flam Labs", "members": 1}])
        asked = self.ok(bob.call("POST", f"/v1/boards/{made['code']}/join"))
        self.assertEqual((asked["org"], asked["role"]), (True, "pending"))
        # Asking is not being in: not counted, not ranked, and the ranking is closed to them.
        self.assertEqual(self.ok(bob.call("GET", "/v1/orgs"))["orgs"][0]["members"], 1)
        self.assertIn({"code": made["code"], "name": "Flam Labs", "org": True, "role": "pending"}, self.ok(bob.call("GET", "/v1/me"))["boards"])
        status, answer = bob.call("GET", f"/v1/boards/{made['code']}")
        self.assertEqual(status, 403)
        self.assertIn("has not let you in yet", answer["error"])
        self.assertEqual(self.ok(ada.call("GET", "/v1/me"))["boards"][0]["pending"], 1)
        self.assertEqual(self.ok(ada.call("POST", f"/v1/orgs/{made['code']}/members", {"action": "allow", "handles": ["BOB"]}))["changed"], ["bob"])
        self.assertEqual(self.ok(bob.call("GET", "/v1/orgs"))["orgs"][0]["members"], 2)
        # Its ranking is read like any board's, by its members.
        self.assertEqual(self.ok(bob.call("GET", f"/v1/boards/{made['code']}"))["board"]["name"], "Flam Labs")

    def test_someone_waiting_is_not_ranked(self):
        ada, bob = self.register("ada"), self.register("bob")
        code = self.ok(ada.call("POST", "/v1/orgs", {"name": "Flam"}), 201)["code"]
        self.ok(bob.call("POST", f"/v1/boards/{code}/join"))
        for person in (ada, bob):
            self.ok(self.put(person, "2026-03-02"))
        view = self.ok(ada.call("GET", f"/v1/boards/{code}?week=2026-W10"))
        self.assertEqual([r["handle"] for r in view["rows"]], ["ada"])
        self.ok(ada.call("POST", f"/v1/orgs/{code}/members", {"action": "allow", "handles": "all"}))
        view = self.ok(ada.call("GET", f"/v1/boards/{code}?week=2026-W10"))
        self.assertEqual(sorted(r["handle"] for r in view["rows"]), ["ada", "bob"])

    def test_only_an_admin_manages_and_each_handle_is_answered_for(self):
        ada, bob, cyd, dee = (self.register(name) for name in ("ada", "bob", "cyd", "dee"))
        code = self.ok(ada.call("POST", "/v1/orgs", {"name": "Flam"}), 201)["code"]
        for person in (bob, cyd, dee):
            self.ok(person.call("POST", f"/v1/boards/{code}/join"))
        self.assertEqual(bob.call("GET", f"/v1/orgs/{code}/members")[0], 403)
        self.assertEqual(bob.call("POST", f"/v1/orgs/{code}/members", {"action": "allow", "handles": "all"})[0], 403)
        roster = self.ok(ada.call("GET", f"/v1/orgs/{code}/members"))["members"]
        self.assertEqual(roster, [{"handle": "bob", "role": "pending"}, {"handle": "cyd", "role": "pending"},
                                  {"handle": "dee", "role": "pending"}, {"handle": "ada", "role": "admin"}])
        answer = self.ok(ada.call("POST", f"/v1/orgs/{code}/members", {"action": "allow", "handles": ["bob", "cyd", "nobody", "ada"]}))
        self.assertEqual(answer["changed"], ["bob", "cyd"])
        self.assertEqual([s["handle"] for s in answer["skipped"]], ["nobody", "ada"])
        # An admin makes another, who can then do the same; someone waiting cannot be made one.
        answer = self.ok(ada.call("POST", f"/v1/orgs/{code}/members", {"action": "admin", "handles": ["bob", "dee"]}))
        self.assertEqual((answer["changed"], answer["skipped"][0]["handle"]), (["bob"], "dee"))
        self.assertEqual(self.ok(bob.call("POST", f"/v1/orgs/{code}/members", {"action": "allow", "handles": "all"}))["changed"], ["dee"])
        self.assertEqual(self.ok(bob.call("POST", f"/v1/orgs/{code}/members", {"action": "allow", "handles": "all"}))["changed"], [])
        self.assertEqual(self.ok(bob.call("POST", f"/v1/orgs/{code}/members", {"action": "remove", "handles": ["cyd", "bob"]}))["changed"], ["cyd"])
        self.assertNotIn(code, {b["code"] for b in self.ok(cyd.call("GET", "/v1/me"))["boards"]})
        self.ok(bob.call("POST", f"/v1/orgs/{code}/members", {"action": "unadmin", "handles": ["ada"]}))
        answer = self.ok(bob.call("POST", f"/v1/orgs/{code}/members", {"action": "unadmin", "handles": ["bob"]}))
        self.assertIn("only admin", answer["skipped"][0]["why"])
        for bad in [{"action": "promote", "handles": ["ada"]}, {"action": "remove", "handles": "all"}, {"action": "allow", "handles": []},
                    {"action": "allow", "handles": ["x y"]}, {"action": "allow"}]:
            self.assertEqual(bob.call("POST", f"/v1/orgs/{code}/members", bad)[0], 400, bad)

    def test_only_those_who_run_the_server_add_people_who_did_not_ask(self):
        ada, bob, cyd = (self.register(name) for name in ("ada", "bob", "cyd"))
        code = self.ok(ada.call("POST", "/v1/orgs", {"name": "Flam"}), 201)["code"]
        other = self.ok(cyd.call("POST", "/v1/orgs", {"name": "Other"}), 201)["code"]
        self.ok(bob.call("POST", f"/v1/boards/{code}/join"))
        status, answer = ada.call("POST", f"/v1/orgs/{code}/members", {"action": "add", "handles": "all"})
        self.assertEqual(status, 403)
        self.assertIn("run this server", answer["error"])
        self.service.owners = {"ada"}
        # An owner adds only to an organisation they are an admin of.
        self.assertEqual(ada.call("POST", f"/v1/orgs/{other}/members", {"action": "add", "handles": "all"})[0], 403)
        answer = self.ok(ada.call("POST", f"/v1/orgs/{code}/members", {"action": "add", "handles": "all"}))
        self.assertEqual(sorted(answer["changed"]), ["bob", "cyd"])
        self.assertEqual([s["handle"] for s in answer["skipped"]], ["ada"])
        roster = {m["handle"]: m["role"] for m in self.ok(ada.call("GET", f"/v1/orgs/{code}/members"))["members"]}
        self.assertEqual(roster, {"ada": "admin", "bob": "member", "cyd": "member"})
        # Cyd stays in the organisation she was in as well.
        self.assertEqual([o["name"] for o in self.ok(ada.call("GET", "/v1/orgs"))["orgs"]], ["Flam", "Other"])
        answer = self.ok(ada.call("POST", f"/v1/orgs/{code}/members", {"action": "add", "handles": ["nobody", "bob"]}))
        self.assertEqual((answer["changed"], len(answer["skipped"])), ([], 2))

    def test_an_organisation_is_never_left_without_an_admin(self):
        ada, bob, cyd = (self.register(name) for name in ("ada", "bob", "cyd"))
        code = self.ok(ada.call("POST", "/v1/orgs", {"name": "Flam"}), 201)["code"]
        for person in (cyd, bob):
            self.ok(person.call("POST", f"/v1/boards/{code}/join"))
        self.ok(ada.call("POST", f"/v1/orgs/{code}/members", {"action": "allow", "handles": ["cyd"]}))
        self.ok(ada.call("DELETE", f"/v1/boards/{code}/membership"))
        # The member takes over, not the one still waiting.
        roles = {b["code"]: b["role"] for b in self.ok(cyd.call("GET", "/v1/me"))["boards"]}
        self.assertEqual(roles[code], "admin")
        self.ok(cyd.call("DELETE", "/v1/me"))
        roles = {b["code"]: b["role"] for b in self.ok(bob.call("GET", "/v1/me"))["boards"]}
        self.assertEqual(roles[code], "admin")

    def test_the_list_needs_a_signature(self):
        status, _ = self.service.handle("GET", "/v1/orgs", {}, b"")
        self.assertEqual(status, 401)

    def test_a_name_is_taken_once_whatever_its_capitals(self):
        ada, bob = self.register("ada"), self.register("bob")
        self.ok(ada.call("POST", "/v1/orgs", {"name": "Flam"}), 201)
        status, answer = bob.call("POST", "/v1/orgs", {"name": "FLAM"})
        self.assertEqual(status, 409)
        self.assertIn("already exists", answer["error"])
        self.assertEqual(len(self.ok(bob.call("GET", "/v1/orgs"))["orgs"]), 1)

    def test_names_are_plain(self):
        ada = self.register("ada")
        for bad in ["", "x", " -dash first", "<b>bold</b>", "a" * 33, "emoji \U0001F600", 7]:
            status, _ = ada.call("POST", "/v1/orgs", {"name": bad})
            self.assertEqual(status, 400, bad)
        self.ok(ada.call("POST", "/v1/orgs", {"name": "O'Neil & Sons Ltd."}), 201)

    def test_a_person_is_in_up_to_five_organisations(self):
        ada, bob = self.register("ada"), self.register("bob")
        codes = [self.ok(ada.call("POST", "/v1/orgs", {"name": f"Org {n}"}), 201)["code"] for n in range(1, 6)]
        friends = self.ok(ada.call("POST", "/v1/boards", {"name": "Friends"}), 201)["code"]
        # In all five at once, an admin of each; the private board is beside them and not counted.
        mine = {b["code"]: b["role"] for b in self.ok(ada.call("GET", "/v1/me"))["boards"]}
        self.assertEqual(mine, dict({code: "admin" for code in codes}, **{friends: "member"}))
        status, answer = ada.call("POST", "/v1/orgs", {"name": "Org 6"})
        self.assertEqual(status, 409)
        self.assertIn("leave one first", answer["error"])
        self.assertEqual(len(self.ok(ada.call("GET", "/v1/orgs"))["orgs"]), 5)
        # Asking to join counts: five asked for is five, and the sixth is refused.
        sixth = self.ok(bob.call("POST", "/v1/orgs", {"name": "Bobs"}), 201)["code"]
        for code in codes[:4]:
            self.assertEqual(self.ok(bob.call("POST", f"/v1/boards/{code}/join"))["role"], "pending")
        status, answer = bob.call("POST", f"/v1/boards/{codes[4]}/join")
        self.assertEqual(status, 409)
        self.assertIn("5 organisations", answer["error"])
        self.refused(ada.call("POST", f"/v1/boards/{sixth}/join"), 409)
        # Asking again for one already asked for is not a sixth, and a private board is always open.
        self.ok(bob.call("POST", f"/v1/boards/{codes[0]}/join"))
        self.ok(bob.call("POST", f"/v1/boards/{friends}/join"))
        # Leaving one makes room.
        self.ok(bob.call("DELETE", f"/v1/boards/{codes[0]}/membership"))
        self.ok(bob.call("POST", f"/v1/boards/{codes[4]}/join"))
        # Those who run the server cannot push anyone past five either.
        self.service.owners = {"ada"}
        self.ok(bob.call("DELETE", f"/v1/boards/{codes[4]}/membership"))
        self.ok(bob.call("POST", "/v1/orgs", {"name": "Bobs too"}), 201)
        added = self.ok(ada.call("POST", f"/v1/orgs/{codes[4]}/members", {"action": "add", "handles": ["bob"]}))
        self.assertEqual(added["changed"], [])
        self.assertIn("5 organisations already", added["skipped"][0]["why"])

    def test_a_private_board_is_not_listed(self):
        ada = self.register("ada")
        self.ok(ada.call("POST", "/v1/boards", {"name": "Friends"}), 201)
        self.assertEqual(self.ok(ada.call("GET", "/v1/orgs"))["orgs"], [])


class Days(BoardsTestCase):
    def test_days_need_a_board_first(self):
        ada = self.register("ada")
        self.refused(self.put(ada, "2026-12-08"), 409)
        self.assertEqual(self.rows("days"), 0)

    def test_personal_chat_is_no_part_of_the_board(self):
        ada, bob = self.member("ada"), self.member("bob")
        # A client from before the rule still sends chat: it is not refused, and not kept.
        self.ok(self.put(ada, "2026-12-08", prose=mode(net=60, median=60, minutes=10), chat=mode(net=20, median=20, minutes=50)))
        self.ok(self.put(bob, "2026-12-08", chat=mode(net=90, minutes=30)))
        self.assertEqual(self.rows("day_modes"), 1)
        view = self.ok(ada.call("GET", "/v1/boards/global?week=2026-W50"))
        # Ada's speed is her prose alone; Bob, who only chatted, has nothing to rank.
        self.assertEqual([(r["handle"], r["value"], r["active_minutes"]) for r in view["rows"]], [("ada", 60.0, 10.0)])
        self.assertEqual(self.ok(ada.call("GET", "/v1/boards/global?week=2026-W50&mode=chat"))["rows"], [])
        # A chat row stored before the rule is left out when the board is read.
        store = self.service.open()
        try:
            store.begin()
            store.put_day(bob.install_id, "2026-12-09", False, None, {"chat": mode(net=90, minutes=30)})
            store.commit()
        finally:
            store.close()
        view = self.ok(ada.call("GET", "/v1/boards/global?week=2026-W50"))
        self.assertEqual([r["handle"] for r in view["rows"]], ["ada"])

    def test_put_replaces_the_day(self):
        ada = self.member("ada")
        self.ok(self.put(ada, "2026-12-08", prose=mode(), coding=mode()))
        self.assertEqual(self.rows("day_modes"), 2)
        self.ok(self.put(ada, "2026-12-08", browser=mode()))
        self.assertEqual(self.rows("day_modes"), 1)
        self.assertEqual(self.rows("days"), 1)

    def test_every_allowed_mode_is_accepted_and_others_refused(self):
        ada = self.member("ada")
        self.ok(self.put(ada, "2026-12-08", **{m: mode(minutes=10) for m in kb.MODES}))
        self.refused(self.put(ada, "2026-12-08", gaming=mode()), 400)

    def test_out_of_range_values_are_refused(self):
        ada = self.member("ada")
        bad = [
            mode(net=300.1), mode(net=-1), mode(accuracy=1.01), mode(accuracy=-0.1), mode(minutes=960.5),
            mode(minutes=-1), mode(words=-1), mode(bursts=-1), mode(words=1.5), mode(net="60"), mode(minutes=None),
            mode(net=True), mode(median=301), mode(rhythm=-0.1),
        ]
        for entry in bad:
            self.refused(self.put(ada, "2026-12-08", prose=entry), 400)
        self.assertEqual(self.rows("days"), 0)
        self.ok(self.put(ada, "2026-12-08", prose=mode(net=300, accuracy=1, minutes=960)))
        self.ok(self.put(ada, "2026-12-08", prose=mode(net=None, accuracy=None, minutes=0, median=None, rhythm=None)))

    def test_anything_beyond_the_agreed_fields_is_refused(self):
        ada = self.member("ada")
        extra = dict(mode(), app="Xcode")
        self.refused(self.put(ada, "2026-12-08", prose=extra), 400)
        missing = mode()
        del missing["rhythm"]
        self.refused(self.put(ada, "2026-12-08", prose=missing), 400)
        body = {"modes": {"prose": mode()}, "goal_met": True, "keys": {"a": 12}}
        self.refused(ada.call("PUT", "/v1/days/2026-12-08", body), 400)
        self.refused(ada.call("PUT", "/v1/days/2026-12-08", {"modes": {"prose": mode()}, "goal_met": 1}), 400)

    def test_nan_and_infinity_are_refused(self):
        ada = self.member("ada")
        body = json.dumps({"modes": {"prose": mode()}, "goal_met": True}).replace("60.0", "NaN").encode()
        timestamp = str(self.now)
        headers = {
            "X-Flurry-Install": ada.install_id, "X-Flurry-Timestamp": timestamp,
            "X-Flurry-Signature": kb.sign(ada.secret, "PUT", "/v1/days/2026-12-08", timestamp, body),
        }
        self.assertEqual(self.service.handle("PUT", "/v1/days/2026-12-08", headers, body)[0], 400)

    def test_bad_days_are_refused(self):
        ada = self.member("ada")
        for day in ["2026-13-01", "2026-02-30", "20261208", "tomorrow", "2026-12-12"]:
            self.refused(self.put(ada, day), 400)
        # One day ahead of the server's date is somebody's today.
        self.ok(self.put(ada, "2026-12-11"))

    def test_plausibility_marks_days_unranked(self):
        ada = self.member("ada")
        self.assertFalse(self.ok(self.put(ada, "2026-12-07", prose=mode(net=221)))["ranked"])
        self.assertTrue(self.ok(self.put(ada, "2026-12-07", prose=mode(net=220)))["ranked"])
        self.assertFalse(self.ok(self.put(ada, "2026-12-07", prose=mode(rhythm=0.049, minutes=30)))["ranked"])
        self.assertTrue(self.ok(self.put(ada, "2026-12-07", prose=mode(rhythm=0.049, minutes=29.9)))["ranked"])
        self.assertTrue(self.ok(self.put(ada, "2026-12-07", prose=mode(rhythm=0.05, minutes=30)))["ranked"])
        self.assertFalse(self.ok(self.put(ada, "2026-12-07", prose=mode(rhythm=None, minutes=30)))["ranked"])
        # One implausible mode leaves the whole day out.
        result = self.ok(self.put(ada, "2026-12-07", prose=mode(), coding=mode(net=250)))
        self.assertFalse(result["ranked"])
        self.assertIn("coding", result["reason"])


class Ranking(BoardsTestCase):
    def test_response_shape(self):
        ada = self.member("ada")
        self.ok(self.put(ada, "2026-12-07"))
        self.ok(self.put(ada, "2026-12-08"))
        view = self.view(ada)
        self.assertEqual(set(view), {"board", "week", "mode", "metric", "notice", "rows", "you"})
        self.assertEqual(view["notice"], "Boards are for fun, not prizes.")
        self.assertEqual(view["board"], {"code": "global", "name": "Global"})
        self.assertEqual((view["week"], view["mode"], view["metric"]), (WEEK, "all", "speed"))
        self.assertEqual(view["rows"], [{"rank": 1, "handle": "ada", "value": 62.0, "active_minutes": 140.0}])
        self.assertEqual(set(view["rows"][0]), {"rank", "handle", "value", "active_minutes"})
        self.assertEqual(view["you"]["rank"], 1)
        self.assertTrue(view["you"]["ranked"])
        self.assertIsNone(view["you"]["reason"])

    def test_needs_1_active_minute_in_the_week_and_mode(self):
        ada = self.member("ada")
        self.ok(self.put(ada, "2026-12-07", prose=mode(minutes=0.8)))
        view = self.view(ada)
        self.assertEqual(view["rows"], [])
        self.assertFalse(view["you"]["ranked"])
        self.assertIn("0.8 of the 1 active minute needed", view["you"]["reason"])
        self.assertEqual(view["you"]["value"], 62.0)
        self.ok(self.put(ada, "2026-12-08", coding=mode(minutes=1)))
        self.assertEqual(len(self.view(ada)["rows"]), 1)
        # In prose alone the minute is not there.
        self.assertEqual(self.view(ada, mode="prose")["rows"], [])
        self.assertEqual(self.view(ada, mode="coding")["you"]["active_minutes"], 1.0)

    def test_a_week_runs_monday_to_sunday(self):
        ada = self.member("ada")
        self.ok(self.put(ada, "2026-12-06", prose=mode(minutes=200)))   # Sunday of the week before
        self.ok(self.put(ada, "2026-12-07", prose=mode(minutes=60)))    # Monday
        self.assertEqual(self.view(ada)["you"]["active_minutes"], 60.0)
        self.assertEqual(self.view(ada, week="2026-W49")["you"]["active_minutes"], 200.0)
        self.assertEqual(self.view(ada, week="all")["you"]["active_minutes"], 260.0)
        self.assertEqual(len(self.view(ada, week="all")["rows"]), 1)

    def test_week_defaults_to_the_current_one_and_bad_queries_are_refused(self):
        ada = self.member("ada")
        self.assertEqual(kb.current_week(kb.datetime.date(2026, 12, 10)), WEEK)
        self.refused(ada.call("GET", "/v1/boards/global?week=2026-50"), 400)
        self.refused(ada.call("GET", "/v1/boards/global?week=2026-W60"), 400)
        self.refused(ada.call("GET", f"/v1/boards/global?week={WEEK}&mode=gaming"), 400)
        self.refused(ada.call("GET", f"/v1/boards/global?week={WEEK}&metric=keys"), 400)

    def test_speed_is_the_burst_weighted_median_of_daily_medians(self):
        ada = self.member("ada")
        self.ok(self.put(ada, "2026-12-07", prose=mode(median=50, bursts=10)))
        self.ok(self.put(ada, "2026-12-08", prose=mode(median=70, bursts=10)))
        self.ok(self.put(ada, "2026-12-09", prose=mode(median=90, bursts=30)))
        # Weights 10, 10, 30: half of 50 is reached inside the 90 group.
        self.assertEqual(self.view(ada)["you"]["value"], 90.0)
        self.ok(self.put(ada, "2026-12-09", prose=mode(median=90, bursts=5)))
        self.assertEqual(self.view(ada)["you"]["value"], 70.0)
        self.assertEqual(kb.weighted_median([(1, 1), (2, 1)]), 1)
        self.assertIsNone(kb.weighted_median([(50, 0)]))

    def test_accuracy_is_weighted_by_active_minutes(self):
        ada = self.member("ada")
        self.ok(self.put(ada, "2026-12-07", prose=mode(accuracy=0.9, minutes=100)))
        self.ok(self.put(ada, "2026-12-08", prose=mode(accuracy=1.0, minutes=300)))
        self.assertEqual(self.view(ada, metric="accuracy")["you"]["value"], 0.975)

    def test_consistency_counts_the_days_typed_whatever_the_goal(self):
        ada, bob = self.member("ada"), self.member("bob")
        # Nobody here has a daily goal, as hardly anyone does: the days typed are what count.
        self.ok(self.put(ada, "2026-12-07", goal_met=True))
        self.ok(self.put(ada, "2026-12-08", goal_met=False))
        self.ok(self.put(ada, "2026-12-09", goal_met=False))
        self.ok(self.put(bob, "2026-12-08", goal_met=False))
        rows = self.view(ada, metric="consistency")["rows"]
        self.assertEqual([(r["rank"], r["handle"], r["value"]) for r in rows], [(1, "ada", 3), (2, "bob", 1)])
        # In one kind of typing: only the days with that kind.
        self.ok(self.put(bob, "2026-12-10", coding=mode()))
        self.assertEqual([(r["handle"], r["value"]) for r in self.view(ada, metric="consistency", mode="coding")["rows"]], [("bob", 1)])

    def test_ranks_order_and_ties(self):
        people = {"ada": 80, "bob": 70, "cyd": 80, "dee": 60}
        clients = {}
        for handle, median in people.items():
            clients[handle] = self.member(handle)
            self.ok(self.put(clients[handle], "2026-12-07", prose=mode(median=median, minutes=130)))
        rows = self.view(clients["dee"])["rows"]
        self.assertEqual([(r["rank"], r["handle"]) for r in rows], [(1, "ada"), (1, "cyd"), (3, "bob"), (4, "dee")])
        self.assertEqual(self.view(clients["dee"])["you"]["rank"], 4)

    def test_hidden_members_are_left_out_but_see_their_own_figure(self):
        ada, bob = self.member("ada"), self.member("bob")
        self.ok(self.put(ada, "2026-12-07", prose=mode(median=80, minutes=130)))
        self.ok(self.put(bob, "2026-12-07", prose=mode(median=70, minutes=130)))
        self.assertEqual(self.ok(ada.call("PUT", "/v1/me", {"hidden": True})), {"hidden": True})
        self.assertEqual([r["handle"] for r in self.view(bob)["rows"]], ["bob"])
        self.assertEqual(self.view(bob)["rows"][0]["rank"], 1)
        own = self.view(ada)
        self.assertEqual([r["handle"] for r in own["rows"]], ["bob"])
        self.assertEqual(own["you"]["value"], 80.0)
        self.assertTrue(own["you"]["hidden"])
        self.assertFalse(own["you"]["ranked"])
        self.assertEqual(own["you"]["reason"], "your rank is hidden")
        self.ok(ada.call("PUT", "/v1/me", {"hidden": False}))
        self.assertEqual([r["handle"] for r in self.view(bob)["rows"]], ["ada", "bob"])
        self.refused(ada.call("PUT", "/v1/me", {"hidden": "yes"}), 400)

    def test_unranked_days_are_left_out(self):
        ada, bob = self.member("ada"), self.member("bob")
        self.ok(self.put(bob, "2026-12-07", prose=mode(median=70, minutes=130)))
        self.ok(self.put(ada, "2026-12-07", prose=mode(net=250, median=250, minutes=130, bursts=500)))
        view = self.view(ada)
        self.assertEqual([r["handle"] for r in view["rows"]], ["bob"])
        self.assertFalse(view["you"]["ranked"])
        self.assertIn("plausibility", view["you"]["reason"])
        # A plausible day beside it counts on its own; the macro day adds nothing to any figure.
        self.ok(self.put(ada, "2026-12-08", prose=mode(median=60, minutes=130)))
        view = self.view(ada)
        self.assertEqual(view["you"]["value"], 60.0)
        self.assertEqual(view["you"]["active_minutes"], 130.0)
        self.assertEqual(self.view(ada, metric="consistency")["you"]["value"], 1)

    def test_rows_never_carry_more_than_the_four_fields(self):
        ada, bob = self.member("ada"), self.member("bob")
        for client in (ada, bob):
            self.ok(self.put(client, "2026-12-07", prose=mode(minutes=130)))
        text = json.dumps(self.view(bob))
        self.assertNotIn(ada.install_id, text)
        self.assertNotIn(ada.secret, text)
        for row in self.view(bob)["rows"]:
            self.assertEqual(set(row), {"rank", "handle", "value", "active_minutes"})


class Voice(BoardsTestCase):
    """Dictations: a count and seconds a day, ranked by minutes spoken."""

    def day(self, client, day, voice=None, typing=True):
        body = {"modes": {"prose": mode()} if typing else {}, "goal_met": False}
        if voice is not None:
            body["voice"] = {"dictations": voice[0], "seconds": voice[1]}
        return client.call("PUT", f"/v1/days/{day}", body)

    def test_people_who_dictated_are_ranked_by_minutes_spoken(self):
        ada, bob, cyd = (self.register(name) for name in ("ada", "bob", "cyd"))
        for person in (ada, bob, cyd):
            self.ok(person.call("POST", "/v1/boards/global/join"))
        self.ok(self.day(ada, "2026-03-02", (4, 90)))
        self.ok(self.day(ada, "2026-03-03", (2, 30)))
        # Bob only dictates: no typing at all that day.
        self.ok(self.day(bob, "2026-03-03", (10, 600), typing=False))
        # Cyd sends typing from a copy that knows nothing of dictation.
        self.ok(self.day(cyd, "2026-03-03"))
        _, view = self.service.handle("GET", "/v1/public/global?week=2026-W10&metric=voice", {}, b"")
        self.assertEqual([(r["rank"], r["handle"], r["value"], r["dictations"]) for r in view["rows"]],
                         [(1, "bob", 10.0, 10), (2, "ada", 2.0, 6)])
        self.assertEqual(view["waiting"], [])
        # The squares are the days dictated: Monday and Tuesday for Ada.
        self.assertEqual(view["rows"][1]["days"], [True, True, False, False, False, False, False])
        own = self.ok(cyd.call("GET", "/v1/boards/global?week=2026-W10&metric=voice"))["you"]
        self.assertEqual((own["ranked"], own["reason"]), (False, "no dictations in the period"))
        # On the speed board nothing about dictation shows, and Bob, with no typing, is not ranked.
        _, speed = self.service.handle("GET", "/v1/public/global?week=2026-W10&metric=speed", {}, b"")
        self.assertEqual(sorted(r["handle"] for r in speed["rows"]), ["ada", "cyd"])
        self.assertTrue(all("dictations" not in r and "voice_days" not in r for r in speed["rows"]))
        self.assertEqual(speed["rows"][0]["days"][:2], [True, True] if speed["rows"][0]["handle"] == "ada" else [False, True])

    def test_the_voice_board_has_measures_of_its_own(self):
        ada, bob = self.register("ada"), self.register("bob")
        for person in (ada, bob):
            self.ok(person.call("POST", "/v1/boards/global/join"))
        self.ok(self.day(ada, "2026-03-02", (4, 90)))
        self.ok(self.day(ada, "2026-03-03", (2, 30)))
        self.ok(self.day(bob, "2026-03-03", (1, 300), typing=False))

        def board(metric):
            _, view = self.service.handle("GET", f"/v1/public/global?week=2026-W10&metric={metric}", {}, b"")
            return [(r["handle"], r["value"]) for r in view["rows"]], view

        self.assertEqual(board("voice")[0], [("bob", 5.0), ("ada", 2.0)])
        self.assertEqual(board("voice_count")[0], [("ada", 6), ("bob", 1)])
        self.assertEqual(board("voice_avg")[0], [("bob", 300.0), ("ada", 20.0)])
        self.assertEqual(board("voice_days")[0], [("ada", 2), ("bob", 1)])
        # Time saved needs a typing speed: Ada types at 62 wpm, so 2 minutes of speech is 300 words,
        # 4.8 minutes of typing, 2.8 saved. Bob never typed, and is left off this one.
        rows, view = board("voice_saved")
        self.assertEqual(rows, [("ada", 2.8)])
        self.assertEqual((view["rows"][0]["dictations"], view["rows"][0]["minutes"]), (6, 2.0))
        own = self.ok(bob.call("GET", "/v1/boards/global?week=2026-W10&metric=voice_saved"))["you"]
        self.assertEqual(own["reason"], "no typing speed in the last 30 days to compare with")
        self.assertEqual(self.service.handle("GET", "/v1/public/global?metric=voice_words", {}, b"")[0], 400)

    def test_time_saved_compares_with_the_months_typing_not_the_days(self):
        ada = self.register("ada")
        self.ok(ada.call("POST", "/v1/boards/global/join"))
        # Typing three weeks earlier, at 62 wpm; on the day itself only dictation.
        self.ok(self.day(ada, "2026-03-02"))
        self.ok(self.day(ada, "2026-03-23", (3, 120), typing=False))
        _, view = self.service.handle("GET", "/v1/public/global?day=2026-03-23&metric=voice_saved", {}, b"")
        self.assertEqual([(r["handle"], r["value"]) for r in view["rows"]], [("ada", 2.8)])
        # Typing from more than 30 days before does not count.
        self.ok(self.day(ada, "2026-05-10", (3, 120), typing=False))
        _, view = self.service.handle("GET", "/v1/public/global?day=2026-05-10&metric=voice_saved", {}, b"")
        self.assertEqual(view["rows"], [])

    def test_measured_words_and_fixes_give_four_more_rankings(self):
        ada, bob, cyd = (self.register(name) for name in ("ada", "bob", "cyd"))
        for person in (ada, bob, cyd):
            self.ok(person.call("POST", "/v1/boards/global/join"))

        def send(person, voice):
            return person.call("PUT", "/v1/days/2026-03-03", {"modes": {"prose": mode()}, "goal_met": False, "voice": voice})

        # Ada counts her words: 280 in 2 minutes, with 6 fixes. Bob sends only time. Cyd fixes a lot.
        self.ok(send(ada, {"dictations": 6, "seconds": 120, "words": 280, "counted_seconds": 120, "fixes": 6}))
        self.ok(send(bob, {"dictations": 2, "seconds": 60}))
        self.ok(send(cyd, {"dictations": 4, "seconds": 60, "words": 150, "counted_seconds": 60, "fixes": 30}))

        def board(metric):
            _, view = self.service.handle("GET", f"/v1/public/global?week=2026-W10&metric={metric}", {}, b"")
            return [(r["handle"], r["value"], r["measured"]) for r in view["rows"]]

        # Voice speed lists only those whose words were counted.
        self.assertEqual(board("voice_speed"), [("cyd", 150.0, True), ("ada", 140.0, True)])
        # Fix rate ranks the fewest first; Bob's words are reckoned at 150 a minute, so his is an estimate.
        self.assertEqual(board("voice_fix"), [("bob", 0.0, False), ("ada", 2.1, True), ("cyd", 20.0, True)])
        # Typing is 62 wpm for all three. Ada: 280 words is 4.52 min of typing, less 2 speaking and
        # 6 fixes at 2 keys each, 310 keys a minute: 4.52 - 2 - 0.04 = 2.5.
        self.assertEqual(board("voice_saved"), [("ada", 2.5, True), ("bob", 1.4, False), ("cyd", 1.2, True)])
        self.assertEqual(board("voice_faster"), [("bob", 2.4, False), ("ada", 2.2, True), ("cyd", 2.0, True)])
        # Share of the time speaking or typing: 70 active minutes of typing each.
        self.assertEqual(board("voice_share"), [("ada", 0.0278, True), ("bob", 0.0141, False), ("cyd", 0.0141, True)])
        own = self.ok(bob.call("GET", "/v1/boards/global?week=2026-W10&metric=voice_speed"))["you"]
        self.assertEqual(own["reason"], "word counting is off, so there is no voice speed")
        own = self.ok(cyd.call("GET", "/v1/boards/global?week=2026-W10&metric=voice_fix"))["you"]
        self.assertEqual((own["ranked"], own["rank"]), (True, 3))

    def test_word_counts_that_cannot_be_are_refused(self):
        ada = self.register("ada")
        self.ok(ada.call("POST", "/v1/boards/global/join"))
        for bad in [{"dictations": 1, "seconds": 60, "words": 100}, {"dictations": 1, "seconds": 60, "counted_seconds": 60},
                    {"dictations": 1, "seconds": 60, "words": 100, "counted_seconds": 90},
                    {"dictations": 1, "seconds": 60, "words": 5000, "counted_seconds": 60},
                    {"dictations": 1, "seconds": 60, "fixes": -1}, {"dictations": 1, "seconds": 60, "fixes": 100001},
                    {"dictations": 1, "seconds": 60, "text": "hello"}]:
            status, _ = ada.call("PUT", "/v1/days/2026-03-02", {"modes": {"prose": mode()}, "goal_met": False, "voice": bad})
            self.assertEqual(status, 400, bad)
        self.ok(ada.call("PUT", "/v1/days/2026-03-02", {"modes": {"prose": mode()}, "goal_met": False,
                                                        "voice": {"dictations": 1, "seconds": 60, "fixes": 3}}))

    def test_a_day_sent_again_replaces_its_dictations(self):
        ada = self.register("ada")
        self.ok(ada.call("POST", "/v1/boards/global/join"))
        self.ok(self.day(ada, "2026-03-02", (4, 90)))
        self.ok(self.day(ada, "2026-03-02", (5, 120)))
        _, view = self.service.handle("GET", "/v1/public/global?day=2026-03-02&metric=voice", {}, b"")
        self.assertEqual((view["rows"][0]["value"], view["rows"][0]["dictations"]), (2.0, 5))

    def test_bad_voice_is_refused(self):
        ada = self.register("ada")
        self.ok(ada.call("POST", "/v1/boards/global/join"))
        for bad in [{"dictations": 1}, {"dictations": 1, "seconds": 5, "words": 9}, {"dictations": -1, "seconds": 5},
                    {"dictations": 1.5, "seconds": 5}, {"dictations": 5001, "seconds": 5}, {"dictations": 1, "seconds": 16 * 3600 + 1},
                    {"dictations": 1, "seconds": "9"}, "lots", None]:
            status, _ = ada.call("PUT", "/v1/days/2026-03-02", {"modes": {"prose": mode()}, "goal_met": False, "voice": bad})
            self.assertEqual(status, 400, bad)
        status, _ = ada.call("PUT", "/v1/days/2026-03-02", {"modes": {"prose": mode()}, "goal_met": False, "audio": "x"})
        self.assertEqual(status, 400)


class OneRequest(BoardsTestCase):
    """What a Mac asks every hour, in two requests instead of over a hundred."""

    def test_ranks_gives_every_board_and_every_ranking_the_single_requests_give(self):
        ada, bob, cyd = self.member("ada"), self.member("bob"), self.member("cyd")
        code = self.ok(ada.call("POST", "/v1/orgs", {"name": "Flam"}), 201)["code"]
        self.ok(bob.call("POST", f"/v1/boards/{code}/join"))
        self.ok(ada.call("POST", f"/v1/orgs/{code}/members", {"action": "allow", "handles": ["bob"]}))
        self.ok(cyd.call("POST", f"/v1/boards/{code}/join"))
        self.ok(self.put(ada, "2026-12-07", prose=mode(median=80, minutes=130), coding=mode(median=40, minutes=30)))
        self.ok(self.put(bob, "2026-12-08", prose=mode(median=70, minutes=90)))
        self.ok(self.put(cyd, "2026-11-02", prose=mode(median=95, minutes=20)))
        self.ok(ada.call("PUT", "/v1/days/2026-12-09", {"modes": {"prose": mode()}, "goal_met": False,
                                                        "voice": {"dictations": 3, "seconds": 90}}))
        for person in (ada, bob):
            answer = self.ok(person.call("GET", f"/v1/ranks?week={WEEK}"))
            self.assertEqual({b["code"] for b in answer["boards"]}, {"global", code})
            for board in answer["boards"]:
                # Two periods, by eight kinds of typing and three measures, and the voice ranking of each.
                self.assertEqual(len(board["views"]), 2 * (7 * 3 + 1))
                for view in board["views"]:
                    single = self.ok(person.call("GET", f"/v1/boards/{board['code']}?week={view['week']}&mode={view['mode']}&metric={view['metric']}"))
                    for key in ("board", "week", "mode", "metric", "rows", "you", "notice"):
                        self.assertEqual(view[key], single[key], (board["code"], view["week"], view["mode"], view["metric"], key))
        mine = {b["code"]: b for b in self.ok(ada.call("GET", f"/v1/ranks?week={WEEK}"))["boards"]}
        self.assertEqual((mine[code]["role"], mine[code]["pending"]), ("admin", 1))
        # Those not ranked yet come with the global week's speed ranking, and nowhere else.
        with_waiting = [(v["week"], v["mode"], v["metric"]) for v in mine["global"]["views"] if "waiting" in v]
        self.assertEqual(with_waiting, [(WEEK, "all", "speed")])
        self.assertEqual([w["handle"] for w in mine["global"]["views"][0]["waiting"]], ["cyd"])
        # Someone still waiting to be let in gets the board with nothing to read.
        theirs = {b["code"]: b for b in self.ok(cyd.call("GET", f"/v1/ranks?week={WEEK}"))["boards"]}
        self.assertEqual((theirs[code]["role"], theirs[code]["views"]), ("pending", []))
        self.assertEqual(ada.call("GET", "/v1/ranks?week=2026-12")[0], 400)
        self.assertEqual(self.service.handle("GET", "/v1/ranks", {}, b"")[0], 401)

    def test_rankings_are_kept_for_two_minutes_and_dropped_when_your_own_day_changes(self):
        ada, bob = self.member("ada"), self.member("bob")
        self.ok(self.put(ada, "2026-12-07", prose=mode(median=80, minutes=130)))

        def speeds(person):
            board = self.ok(person.call("GET", f"/v1/ranks?week={WEEK}"))["boards"][0]
            return [(r["handle"], r["value"]) for r in board["views"][0]["rows"]]

        self.assertEqual(speeds(ada), [("ada", 80.0)])
        # Bob's own day reaches the ranking at once: sending it drops what was kept for his boards.
        self.ok(self.put(bob, "2026-12-08", prose=mode(median=90, minutes=60)))
        self.assertEqual(speeds(bob), [("bob", 90.0), ("ada", 80.0)])
        # A change made behind the service's back is seen once the two minutes are up.
        store = self.service.open()
        try:
            store.begin()
            store.set_hidden(bob.install_id, True)
            store.commit()
        finally:
            store.close()
        self.assertEqual(speeds(ada), [("bob", 90.0), ("ada", 80.0)])
        self.now += 121
        self.assertEqual(speeds(ada), [("ada", 80.0)])

    def test_several_days_go_in_one_request_and_each_is_answered_for(self):
        ada = self.member("ada")
        good = {"modes": {"prose": mode()}, "goal_met": True}
        answer = self.ok(ada.call("POST", "/v1/days", {"days": {
            "2026-12-07": good, "2026-12-08": {"modes": {"prose": mode()}, "goal_met": False, "voice": {"dictations": 2, "seconds": 30}},
            "2026-12-09": {"modes": {"nonsense": mode()}, "goal_met": False}, "2026-13-40": good,
        }}))
        results = answer["results"]
        self.assertEqual(results["2026-12-07"], {"day": "2026-12-07", "ranked": True, "reason": None})
        self.assertTrue(results["2026-12-08"]["ranked"])
        self.assertIn("unknown mode", results["2026-12-09"]["error"])
        self.assertIn("error", results["2026-13-40"])
        self.assertEqual(self.rows("days"), 2)
        self.assertEqual(self.view(ada, metric="consistency")["rows"][0]["value"], 2)
        for bad in [{}, {"days": {}}, {"days": []}, {"days": {"2026-12-07": good}, "more": 1},
                    {"days": {f"2026-11-{d:02d}": good for d in range(1, 31)} | {f"2026-12-{d:02d}": good for d in range(1, 3)}}]:
            self.assertEqual(ada.call("POST", "/v1/days", bad)[0], 400)
        stranger = self.register("stranger")
        self.assertEqual(stranger.call("POST", "/v1/days", {"days": {"2026-12-07": good}})[0], 409)


class Leaving(BoardsTestCase):
    def test_leaving_the_last_board_deletes_days_at_once(self):
        ada = self.register("ada")
        code = self.ok(ada.call("POST", "/v1/boards", {"name": "Team"}), 201)["code"]
        self.ok(ada.call("POST", "/v1/boards/global/join"))
        self.ok(self.put(ada, "2026-12-07"))
        self.assertFalse(self.ok(ada.call("DELETE", f"/v1/boards/{code}/membership"))["days_deleted"])
        self.assertEqual(self.rows("days"), 1)
        self.assertTrue(self.ok(ada.call("DELETE", "/v1/boards/global/membership"))["days_deleted"])
        self.assertEqual(self.rows("days"), 0)
        self.assertEqual(self.rows("day_modes"), 0)
        # The install is still there, so the person can join again.
        self.ok(ada.call("GET", "/v1/me"))

    def test_delete_me_removes_install_memberships_and_days(self):
        ada, bob = self.member("ada"), self.member("bob")
        code = self.ok(ada.call("POST", "/v1/boards", {"name": "Solo"}), 201)["code"]
        self.ok(self.put(ada, "2026-12-07", prose=mode(minutes=130)))
        self.ok(self.put(bob, "2026-12-07", prose=mode(minutes=130)))
        self.assertEqual(self.ok(ada.call("DELETE", "/v1/me")), {"deleted": True})
        # Bob, his membership of the global board and his one day are all that is left.
        for table, left in [("installs", 1), ("memberships", 1), ("days", 1), ("day_modes", 1), ("boards", 1)]:
            self.assertEqual(self.rows(table), left, table)
        self.refused(ada.call("GET", "/v1/me"), 401)
        self.assertEqual([r["handle"] for r in self.view(bob)["rows"]], ["bob"])
        # The handle is free again.
        self.register("ada")


class PublicBoard(BoardsTestCase):
    def public(self, query=f"?week={WEEK}"):
        return self.service.handle("GET", "/v1/public/global" + query, {}, b"")

    def test_anyone_may_read_the_global_board_and_gets_no_you(self):
        ada, bob = self.member("ada"), self.member("bob")
        self.ok(self.put(ada, "2026-12-07", prose=mode(minutes=130, median=70.0)))
        self.ok(self.put(bob, "2026-12-07", prose=mode(minutes=130, median=80.0)))
        view = self.ok(self.public())
        self.assertEqual(set(view), {"board", "week", "mode", "metric", "notice", "rows", "ranked", "waiting", "minimum_active_minutes"})
        self.assertEqual(view["waiting"], [])
        self.assertEqual(view["minimum_active_minutes"], 1)
        self.assertEqual([(r["rank"], r["handle"], r["value"]) for r in view["rows"]], [(1, "bob", 80.0), (2, "ada", 70.0)])
        self.assertEqual(view["ranked"], 2)
        for row in view["rows"]:
            self.assertEqual(set(row), {"rank", "handle", "value", "active_minutes", "days", "speed", "accuracy", "previous_rank", "picture"})

    def test_a_week_shows_days_typed_both_figures_and_last_weeks_rank(self):
        ada, bob, cy = self.member("ada"), self.member("bob"), self.member("cyd")
        # The week before (W49): ada first, bob second, cy not ranked.
        self.ok(self.put(ada, "2026-12-01", prose=mode(minutes=30, median=90.0)))
        self.ok(self.put(bob, "2026-12-01", prose=mode(minutes=30, median=60.0)))
        # This week (W50, Monday 2026-12-07): bob first, cy second, ada third.
        self.ok(self.put(bob, "2026-12-07", prose=mode(minutes=20, median=80.0, accuracy=0.9)))
        self.ok(self.put(bob, "2026-12-09", coding=mode(minutes=20, median=80.0, accuracy=0.8)))
        self.now += 6 * 86400   # the week has run its course
        self.ok(self.put(cy, "2026-12-13", prose=mode(minutes=30, median=75.0)))
        self.ok(self.put(ada, "2026-12-08", prose=mode(minutes=30, median=70.0)))
        rows = {r["handle"]: r for r in self.ok(self.public())["rows"]}
        self.assertEqual([rows[h]["rank"] for h in ("bob", "cyd", "ada")], [1, 2, 3])
        self.assertEqual([rows[h]["previous_rank"] for h in ("bob", "cyd", "ada")], [2, None, 1])
        self.assertEqual(rows["bob"]["days"], [True, False, True, False, False, False, False])
        self.assertEqual(rows["cyd"]["days"], [False] * 6 + [True])
        self.assertEqual((rows["bob"]["speed"], rows["bob"]["accuracy"]), (80.0, 0.85))
        # A mode filter narrows the days and the figures with it.
        coding = {r["handle"]: r for r in self.ok(self.public(f"?week={WEEK}&mode=coding"))["rows"]}
        self.assertEqual(coding["bob"]["days"], [False, False, True, False, False, False, False])
        self.assertEqual(coding["bob"]["accuracy"], 0.8)
        # A day and a month rank the same way, each against the period before it.
        day = {r["handle"]: r for r in self.ok(self.public("?day=2026-12-07"))["rows"]}
        self.assertEqual(list(day), ["bob"])
        self.assertEqual((day["bob"]["days"], day["bob"]["previous_rank"]), ([True], None))
        month = self.ok(self.public("?month=2026-12"))
        self.assertEqual(month["week"], "2026-12")
        rows = {r["handle"]: r for r in month["rows"]}
        # Medians over the whole month: bob 80, cyd 75, ada 70 (the lower of her 90 and 70).
        self.assertEqual([r["handle"] for r in month["rows"]], ["bob", "cyd", "ada"])
        self.assertEqual(len(rows["ada"]["days"]), 31)
        self.assertEqual([i + 1 for i, on in enumerate(rows["ada"]["days"]) if on], [1, 8])
        self.assertEqual(rows["ada"]["previous_rank"], None)
        self.assertEqual(len(self.ok(self.public("?month=2026-02"))["rows"]), 0)
        for bad in ("?day=2026-13-40", "?month=2026-13", "?month=nope", "?week=2026-12-07x"):
            self.refused(self.public(bad), 400)
        # All time has no week to draw: the rows stay as they were.
        for row in self.ok(self.public("?week=all"))["rows"]:
            self.assertEqual(set(row), {"rank", "handle", "value", "active_minutes", "picture"})
        # A hidden member's days are in no row.
        self.ok(bob.call("PUT", "/v1/me", {"hidden": True}))
        self.assertNotIn("bob", [r["handle"] for r in self.ok(self.public())["rows"]])

    def test_hidden_members_and_short_weeks_are_not_shown(self):
        ada, bob = self.member("ada"), self.member("bob")
        self.ok(self.put(ada, "2026-12-07", prose=mode(minutes=130)))
        self.ok(self.put(bob, "2026-12-07", prose=mode(minutes=0.8)))
        self.ok(ada.call("PUT", "/v1/me", {"hidden": True}))
        view = self.ok(self.public())
        self.assertEqual(view["rows"], [])
        # Bob is on the board with too little typing to rank: listed as waiting, with no figure.
        # Ada, hidden, is in neither list.
        self.assertEqual(view["waiting"], [{"handle": "bob", "active_minutes": 0.8, "picture": False}])

    def test_everyone_not_hidden_is_listed_ranked_or_waiting(self):
        ada, bob, cy, dee = self.member("ada"), self.member("bob"), self.member("cyd"), self.member("dee")
        self.ok(self.put(ada, "2026-12-07", prose=mode(minutes=30)))
        self.ok(self.put(bob, "2026-12-07", prose=mode(minutes=0.4)))
        self.ok(self.put(cy, "2026-12-07", prose=mode(minutes=0.8)))
        view = self.ok(self.public())
        self.assertEqual([r["handle"] for r in view["rows"]], ["ada"])
        # Most typing first; dee has sent nothing yet and still shows, at zero.
        self.assertEqual(view["waiting"], [
            {"handle": "cyd", "active_minutes": 0.8, "picture": False}, {"handle": "bob", "active_minutes": 0.4, "picture": False},
            {"handle": "dee", "active_minutes": 0, "picture": False},
        ])

    def test_mode_metric_and_week_are_checked(self):
        self.ok(self.public("?mode=coding&metric=accuracy&week=all"))
        self.ok(self.public(""))
        self.refused(self.public("?mode=nope"), 400)
        self.refused(self.public("?metric=nope"), 400)
        self.refused(self.public("?week=nope"), 400)

    def test_no_other_board_and_nothing_else_is_public(self):
        ada = self.member("ada")
        code = self.ok(ada.call("POST", "/v1/boards", {"name": "Team"}), 201)["code"]
        self.refused(self.service.handle("GET", f"/v1/public/{code}", {}, b""), 401)
        self.refused(self.service.handle("GET", f"/v1/boards/{code}", {}, b""), 401)
        self.refused(self.service.handle("GET", "/v1/boards/global", {}, b""), 401)
        self.refused(self.service.handle("GET", "/v1/me", {}, b""), 401)
        self.refused(self.service.handle("POST", "/v1/public/global", {}, b""), 401)


class Stats(BoardsTestCase):
    """The public Stats page's data: anonymous totals for the global board, and a few awards."""

    TOTAL_KEYS = {"active_minutes", "clean_words", "bursts", "days_on_goal"}
    AWARD_KEYS = {"key", "title", "blurb", "handle", "value", "unit"}

    def stats(self, query=f"?week={WEEK}"):
        return self.service.handle("GET", "/v1/public/stats" + query, {}, b"")

    def figures(self, **changes):
        """A mode's day with plain figures that no award is won by chance."""
        return mode(**{"net": 60.0, "accuracy": 0.9, "minutes": 10.0, "words": 100, "median": 60.0, "bursts": 10, "rhythm": 0.5, **changes})

    def awards(self, view):
        return {a["key"]: (a["handle"], a["value"]) for a in view["awards"]}

    def test_an_empty_board_has_zero_totals_and_no_awards(self):
        view = self.ok(self.stats())
        self.assertEqual(view["typists"], 0)
        self.assertEqual(view["totals"], {"active_minutes": 0.0, "clean_words": 0, "bursts": 0, "days_on_goal": 0})
        self.assertEqual((view["modes"], view["awards"], view["weekdays"]), ([], [], [0.0] * 7))
        self.assertEqual((view["week"], view["notice"]), (WEEK, "Boards are for fun, not prizes."))

    def test_totals_modes_and_weekdays_add_up(self):
        self.now += 4 * 86400   # Monday the 14th, so that Sunday the 13th is in the past
        ada, bob = self.member("ada"), self.member("bob")
        f = self.figures
        self.ok(self.put(ada, "2026-12-07", True, prose=f(minutes=60, words=900, bursts=40, net=60),
                         coding=f(minutes=30, words=50, bursts=5, net=40)))
        self.ok(self.put(ada, "2026-12-09", False, browser=f(minutes=30, words=300, bursts=10, net=80)))
        self.ok(self.put(bob, "2026-12-07", True, prose=f(minutes=20, words=100, bursts=4, net=90)))
        self.ok(self.put(bob, "2026-12-13", True, prose=f(minutes=10, words=100, bursts=6, net=60)))
        view = self.ok(self.stats())
        self.assertEqual(view["typists"], 2)
        self.assertEqual(view["totals"], {"active_minutes": 150.0, "clean_words": 1450, "bursts": 65, "days_on_goal": 3})
        # Most time first; equal times by name. Code modes carry no speed.
        self.assertEqual(view["modes"], [
            {"mode": "prose", "active_minutes": 90.0, "share": 0.6, "net_wpm": 66.7},
            {"mode": "browser", "active_minutes": 30.0, "share": 0.2, "net_wpm": 80.0},
            {"mode": "coding", "active_minutes": 30.0, "share": 0.2},
        ])
        self.assertAlmostEqual(sum(m["share"] for m in view["modes"]), 1.0, places=3)
        self.assertEqual(sum(m["active_minutes"] for m in view["modes"]), view["totals"]["active_minutes"])
        self.assertEqual(view["weekdays"], [110.0, 0.0, 30.0, 0.0, 0.0, 0.0, 10.0])
        self.assertEqual(sum(view["weekdays"]), view["totals"]["active_minutes"])

    def test_each_award_goes_to_the_right_handle_with_the_right_value(self):
        f = self.figures
        people = {name: self.member(name) for name in ("mara", "wordy", "sharp", "fast", "steady", "daily", "multi")}
        # mara's coding speed is not a sprint: code has no words per minute.
        self.ok(self.put(people["mara"], "2026-12-07", False, prose=f(minutes=200, words=500)))
        self.ok(self.put(people["mara"], "2026-12-08", False, coding=f(minutes=10, median=250, words=10)))
        self.ok(self.put(people["wordy"], "2026-12-07", False, prose=f(minutes=60, words=5000)))
        self.ok(self.put(people["sharp"], "2026-12-07", False, prose=f(minutes=60, accuracy=0.99)))
        self.ok(self.put(people["fast"], "2026-12-07", False, prose=f(minutes=60, median=120)))
        self.ok(self.put(people["steady"], "2026-12-07", False, prose=f(minutes=60, rhythm=0.12)))
        for day in ("2026-12-07", "2026-12-08", "2026-12-09", "2026-12-10"):
            self.ok(self.put(people["daily"], day, True, prose=f(minutes=10)))
        self.ok(self.put(people["multi"], "2026-12-07", False, prose=f(minutes=20), prompting=f(minutes=10),
                         browser=f(minutes=1), coding=f(minutes=0.9)))
        view = self.ok(self.stats())
        self.assertEqual(self.awards(view), {
            "marathoner": ("mara", 210.0), "wordsmith": ("wordy", 5000), "sharpshooter": ("sharp", 99.0),
            "sprinter": ("fast", 120.0), "metronome": ("steady", 12.0), "regular": ("daily", 4), "polyglot": ("multi", 3),
        })
        self.assertEqual([a["key"] for a in view["awards"]],
                         ["marathoner", "wordsmith", "sharpshooter", "sprinter", "metronome", "regular", "polyglot"])
        self.assertEqual([a["title"] for a in view["awards"]][-1], "All-rounder")
        self.assertEqual([a["unit"] for a in view["awards"]], ["min", "words", "%", "wpm", "% variation", "days", "modes"])
        for award in view["awards"]:
            self.assertEqual(set(award), self.AWARD_KEYS)
            self.assertIn("in the week", award["blurb"])

    def test_awards_with_nobody_qualified_are_left_out(self):
        ada = self.member("ada")
        # Nobody has a second kind of typing or a day on goal; every other award has a winner.
        self.ok(self.put(ada, "2026-12-07", False, prose=self.figures(minutes=29, median=None, accuracy=None, rhythm=None)))
        keys = [a["key"] for a in self.ok(self.stats())["awards"]]
        self.assertEqual(keys, ["marathoner", "wordsmith"])

    def test_a_hidden_member_and_a_machine_typed_day_are_left_out_of_everything(self):
        f = self.figures
        ada, ghost, cheat = self.member("ada"), self.member("ghost"), self.member("cheat")
        self.ok(self.put(ada, "2026-12-07", True, prose=f(minutes=20, words=100, bursts=10)))
        self.ok(self.put(ghost, "2026-12-07", True, prose=f(minutes=500, words=99999, bursts=999, accuracy=1.0, median=200)))
        self.ok(ghost.call("PUT", "/v1/me", {"hidden": True}))
        # cheat's first day is flagged (over 220 net wpm); the second one is fine.
        self.assertFalse(self.ok(self.put(cheat, "2026-12-07", True, prose=f(minutes=400, words=88888, bursts=888, net=250)))["ranked"])
        self.ok(self.put(cheat, "2026-12-08", False, prose=f(minutes=6, words=1, bursts=1)))
        view = self.ok(self.stats())
        self.assertEqual(view["typists"], 2)
        self.assertEqual(view["totals"], {"active_minutes": 26.0, "clean_words": 101, "bursts": 11, "days_on_goal": 1})
        self.assertEqual(view["weekdays"], [20.0, 6.0, 0.0, 0.0, 0.0, 0.0, 0.0])
        self.assertEqual(self.awards(view)["marathoner"], ("ada", 20.0))
        self.assertEqual(self.awards(view)["wordsmith"], ("ada", 100))
        self.assertNotIn("ghost", json.dumps(view))
        # A member whose only day is flagged is not a typist at all.
        self.ok(self.put(cheat, "2026-12-08", False, prose=f(net=250)))
        self.assertEqual(self.ok(self.stats())["typists"], 1)
        # Hiding is undone by the member: they count again.
        self.ok(ghost.call("PUT", "/v1/me", {"hidden": False}))
        self.assertEqual(self.ok(self.stats())["totals"]["clean_words"], 100 + 99999)

    def test_under_1_minute_is_counted_in_the_totals_but_wins_nothing(self):
        f = self.figures
        ada, tiny = self.member("ada"), self.member("tiny")
        self.ok(self.put(ada, "2026-12-07", False, prose=f(minutes=1, words=10)))
        self.ok(self.put(tiny, "2026-12-07", True, prose=f(minutes=0.9, words=5000, accuracy=1.0, median=300, rhythm=0.06)))
        view = self.ok(self.stats())
        self.assertEqual(view["typists"], 2)
        self.assertEqual(view["totals"]["clean_words"], 5010)
        self.assertEqual(view["totals"]["days_on_goal"], 1)
        self.assertEqual(view["totals"]["active_minutes"], 1.9)
        self.assertEqual(view["awards"][0]["handle"], "ada")
        self.assertEqual({a["handle"] for a in view["awards"]}, {"ada"})
        self.assertEqual(self.awards(view)["wordsmith"], ("ada", 10))
        # The minutes in a period are summed over days and modes before the check.
        self.ok(self.put(tiny, "2026-12-08", False, browser=f(minutes=0.1, words=1)))
        self.assertEqual(self.awards(self.ok(self.stats()))["wordsmith"], ("tiny", 5001))

    def test_ties_go_to_the_handle_that_sorts_first(self):
        # Registered in the opposite order, and with a capital that sorts before lower case in ASCII.
        for name in ("Bob", "ann"):
            client = self.member(name)
            self.ok(self.put(client, "2026-12-07", True, prose=self.figures(minutes=30), browser=self.figures(minutes=30)))
        view = self.ok(self.stats())
        self.assertEqual({a["handle"] for a in view["awards"]}, {"ann"})
        self.assertEqual(len(view["awards"]), 7)

    def test_week_all_covers_every_week(self):
        ada = self.member("ada")
        self.ok(self.put(ada, "2026-12-06", True, prose=self.figures(minutes=15)))   # Sunday of W49
        self.ok(self.put(ada, "2026-12-07", True, prose=self.figures(minutes=30)))   # Monday of W50
        self.assertEqual(self.ok(self.stats())["totals"]["active_minutes"], 30.0)
        everything = self.ok(self.stats("?week=all"))
        self.assertEqual((everything["week"], everything["totals"]["active_minutes"]), ("all", 45.0))
        self.assertEqual(everything["weekdays"], [30.0, 0, 0, 0, 0, 0, 15.0])
        self.assertEqual(everything["awards"][0]["handle"], "ada")
        self.assertIn("across all time", everything["awards"][0]["blurb"])
        self.assertEqual(self.ok(self.stats("?week=2026-W49"))["totals"]["active_minutes"], 15.0)
        self.assertEqual(self.ok(self.stats("?week=2026-W48"))["typists"], 0)

    def test_the_week_defaults_to_the_current_one_and_a_bad_week_is_refused(self):
        self.assertEqual(self.ok(self.stats(""))["week"], kb.current_week())
        for query in ("?week=nope", "?week=2026-50", "?week=2026-W60", "?week=2026-W00", "?week=ALL"):
            self.refused(self.stats(query), 400)

    def test_it_needs_no_signature_and_shows_nothing_beyond_the_listed_fields(self):
        ada, bob = self.member("ada"), self.member("bob")
        for client in (ada, bob):
            self.ok(self.put(client, "2026-12-07", True, prose=self.figures(minutes=130), coding=self.figures(minutes=30)))
        view = self.ok(self.stats())          # sent with no headers at all
        self.assertEqual(set(view), {"week", "notice", "typists", "totals", "modes", "weekdays", "awards"})
        self.assertEqual(set(view["totals"]), self.TOTAL_KEYS)
        self.assertEqual({tuple(sorted(m)) for m in view["modes"]},
                         {("active_minutes", "mode", "net_wpm", "share"), ("active_minutes", "mode", "share")})
        self.assertEqual(len(view["weekdays"]), 7)
        for award in view["awards"]:
            self.assertEqual(set(award), self.AWARD_KEYS)
        text = json.dumps(view)
        for client in (ada, bob):
            self.assertNotIn(client.install_id, text)
            self.assertNotIn(client.secret, text)
        # Read only, and no other board's statistics.
        self.refused(self.service.handle("POST", "/v1/public/stats", {}, b""), 401)
        self.refused(self.service.handle("DELETE", "/v1/public/stats", {}, b""), 401)
        self.refused(self.service.handle("GET", "/v1/public/stats/extra", {}, b""), 401)


class FakeProvider:
    """Stands in for GitHub or Google: the code `for-<n>` signs in account number n."""

    def __init__(self, name):
        self.name, self.title = name, name.title()

    def authorize_url(self, state, redirect_uri):
        return f"https://{self.name}.example/authorize?state={state}&redirect_uri={redirect_uri}"

    def account(self, code, redirect_uri):
        if not code.startswith("for-"):
            raise kb.SignInError("bad code")
        return f"{self.name}:{code[4:]}"

    def identity(self, code, redirect_uri):
        # As the real ones: GitHub's picture comes from the account number, Google's from the sign-in.
        account = self.account(code, redirect_uri)
        return account, (f"https://lh3.googleusercontent.com/a/photo-of-{code[4:]}xxxx" if self.name == "google" else None)


class SigningIn(BoardsTestCase):
    def setUp(self):
        super().setUp()
        self.service = kb.Service(
            self.address, clock=lambda: self.now, public_url="https://boards.example",
            providers={"github": FakeProvider("github"), "google": FakeProvider("google")}, open_registration=False,
        )

    def call(self, method, path, body=None, token=None, form=None):
        data = form.encode() if form is not None else (b"" if body is None else json.dumps(body).encode())
        return self.service.handle(method, path, {"X-Flurry-Session-Token": token} if token else {}, data)

    def start(self, provider="github"):
        return self.ok(self.call("POST", "/v1/auth/sessions", {"provider": provider}), 201)

    def browser(self, session, account="7", provider="github"):
        """What the person does in the browser: sign in at the provider, then press Continue."""
        status, redirect = self.call("GET", f"/v1/auth/sessions/{session['session']}/go")
        self.assertEqual(status, 302)
        self.assertIn(f"state={session['session']}", redirect.url)
        self.assertIn(f"redirect_uri=https://boards.example/v1/auth/callback/{provider}", redirect.url)
        status, page = self.call("GET", f"/v1/auth/callback/{provider}?code=for-{account}&state={session['session']}")
        self.assertEqual(status, 200, page.html)
        self.assertIn(session["code"], page.html)
        confirm = page.html.split('name="confirm" value="')[1].split('"')[0]
        status, page = self.call("POST", f"/v1/auth/sessions/{session['session']}/confirm", form=f"confirm={confirm}")
        self.assertEqual(status, 200, page.html)

    def poll(self, session):
        return self.call("GET", f"/v1/auth/sessions/{session['session']}", token=session["token"])

    def test_the_board_passes_on_profile_pictures_and_they_can_be_switched_off(self):
        asked = []
        def fetch(url):
            asked.append(url)
            return ("image/png", b"PNG-bytes") if "broken" not in url else None
        self.service.fetch_image = fetch
        ada = self.sign_in("ada", account="41", provider="github")
        gus = self.sign_in("gus", account="52", provider="google")
        public = lambda path: self.service.handle("GET", path, {}, b"")

        status, image = public("/v1/public/avatar/ada")
        self.assertEqual((status, image.kind, image.data), (200, "image/png", b"PNG-bytes"))
        self.assertEqual(asked[-1], "https://avatars.githubusercontent.com/u/41?s=96&v=4")
        status, image = public("/v1/public/avatar/GUS")   # a handle name, whatever its case
        self.assertEqual(status, 200)
        self.assertEqual(asked[-1], "https://lh3.googleusercontent.com/a/photo-of-52xxxx=s96-c")
        rows = self.ok(public("/v1/public/global"))["waiting"]
        self.assertEqual({r["handle"]: r["picture"] for r in rows}, {"ada": True, "gus": True})

        # Nobody by that name, or a name that is not one: nothing, and nothing is fetched.
        before = len(asked)
        for path in ("/v1/public/avatar/nobody", "/v1/public/avatar/a%20b", "/v1/public/avatar/x"):
            self.assertEqual(public(path)[0], 404)
        self.assertEqual(len(asked), before)

        # Switched off, it is gone from the rows and from the address; a hidden rank hides it too.
        self.assertEqual(self.ok(ada.call("PUT", "/v1/me", {"picture": False})), {"picture": False})
        self.assertEqual(public("/v1/public/avatar/ada")[0], 404)
        self.assertFalse(self.ok(ada.call("GET", "/v1/me"))["picture"])
        rows = self.ok(public("/v1/public/global"))["waiting"]
        self.assertEqual({r["handle"]: r["picture"] for r in rows}, {"ada": False, "gus": True})
        self.ok(ada.call("PUT", "/v1/me", {"picture": True}))
        self.assertEqual(public("/v1/public/avatar/ada")[0], 200)
        self.ok(gus.call("PUT", "/v1/me", {"hidden": True}))
        self.assertEqual(public("/v1/public/avatar/gus")[0], 404)
        self.refused(ada.call("PUT", "/v1/me", {"picture": "yes"}), 400)

    def sign_in(self, handle, account="7", provider="github"):
        session = self.start(provider)
        self.browser(session, account, provider)
        self.assertEqual(self.ok(self.poll(session)), {"status": "needs_handle"})
        body = self.ok(self.call("POST", f"/v1/auth/sessions/{session['session']}/register", {"handle": handle}, token=session["token"]), 201)
        return Client(self.service, body["install_id"], body["secret"])

    def test_a_new_person_signs_in_picks_a_handle_and_is_on_the_global_board(self):
        session = self.start()
        self.assertEqual(set(session), {"session", "token", "code", "url", "expires_in"})
        self.assertEqual(session["url"], f"https://boards.example/v1/auth/sessions/{session['session']}/go")
        self.assertEqual(len(session["code"]), 4)
        self.assertEqual(self.ok(self.poll(session)), {"status": "pending"})
        self.browser(session)
        self.assertEqual(self.ok(self.poll(session)), {"status": "needs_handle"})
        register = f"/v1/auth/sessions/{session['session']}/register"
        self.refused(self.call("POST", register, {"handle": "no"}, token=session["token"]), 400)
        body = self.ok(self.call("POST", register, {"handle": "ada"}, token=session["token"]), 201)
        self.assertEqual(set(body), {"status", "install_id", "secret", "handle"})
        ada = Client(self.service, body["install_id"], body["secret"])
        self.assertEqual(self.ok(ada.call("GET", "/v1/me"))["boards"], [{"code": "global", "name": "Global", "org": False, "role": "member"}])
        self.ok(self.put(ada, "2026-12-07", prose=mode(minutes=130)))
        # The session is spent.
        self.refused(self.poll(session), 410)
        self.assertEqual(self.rows("sessions"), 0)

    def test_only_the_account_number_is_kept(self):
        self.sign_in("ada", account="7")
        store = self.service.open()
        try:
            self.assertIsNotNone(store.install_of_account("github:7"))
            self.assertIsNone(store.install_of_account("google:7"))
        finally:
            store.close()

    def test_signing_in_again_gives_the_same_handle_and_new_credentials(self):
        first = self.sign_in("ada", account="7")
        session = self.start()
        self.browser(session, account="7")
        body = self.ok(self.poll(session))
        self.assertEqual((body["status"], body["handle"], body["install_id"]), ("signed_in", "ada", first.install_id))
        self.assertNotEqual(body["secret"], first.secret)
        self.refused(first.call("GET", "/v1/me"), 401)
        self.ok(Client(self.service, body["install_id"], body["secret"]).call("GET", "/v1/me"))
        self.assertEqual(self.rows("installs"), 1)

    def test_github_and_google_accounts_are_different_people(self):
        self.sign_in("ada", account="7", provider="github")
        self.sign_in("bob", account="7", provider="google")
        self.assertEqual(self.rows("installs"), 2)

    def test_a_taken_handle_is_refused_and_another_can_be_tried(self):
        self.sign_in("ada", account="7")
        session = self.start()
        self.browser(session, account="8")
        register = f"/v1/auth/sessions/{session['session']}/register"
        self.refused(self.call("POST", register, {"handle": "ADA"}, token=session["token"]), 409)
        self.ok(self.call("POST", register, {"handle": "bob"}, token=session["token"]), 201)

    def test_handles_can_be_checked_before_signing_in(self):
        self.sign_in("ada")
        self.assertEqual(self.ok(self.call("GET", "/v1/handles/Ada")), {"handle": "Ada", "available": False})
        self.assertEqual(self.ok(self.call("GET", "/v1/handles/bob")), {"handle": "bob", "available": True})
        self.refused(self.call("GET", "/v1/handles/a%20b"), 400)

    def test_the_app_needs_its_token_and_the_browser_needs_the_button(self):
        session = self.start()
        self.refused(self.call("GET", f"/v1/auth/sessions/{session['session']}"), 401)
        self.refused(self.call("GET", f"/v1/auth/sessions/{session['session']}", token="0" * 64), 401)
        self.refused(self.call("POST", f"/v1/auth/sessions/{session['session']}/register", {"handle": "ada"}, token=session["token"]), 409)
        # Signed in at the provider, but Continue not pressed: still pending, and no handle yet.
        self.call("GET", f"/v1/auth/callback/github?code=for-7&state={session['session']}")
        self.assertEqual(self.ok(self.poll(session)), {"status": "pending"})
        self.refused(self.call("POST", f"/v1/auth/sessions/{session['session']}/register", {"handle": "ada"}, token=session["token"]), 409)
        status, page = self.call("POST", f"/v1/auth/sessions/{session['session']}/confirm", form="confirm=wrong")
        self.assertEqual(status, 400)
        self.assertEqual(self.ok(self.poll(session)), {"status": "pending"})

    def test_a_callback_cannot_be_replayed_or_crossed_between_providers(self):
        session = self.start("github")
        self.assertEqual(self.call("GET", f"/v1/auth/callback/google?code=for-7&state={session['session']}")[0], 410)
        self.assertEqual(self.call("GET", f"/v1/auth/callback/github?state={session['session']}")[0], 400)
        self.assertEqual(self.call("GET", f"/v1/auth/callback/github?code=nope&state={session['session']}")[0], 502)
        self.assertEqual(self.call("GET", f"/v1/auth/callback/github?code=for-7&state={session['session']}")[0], 200)
        self.assertEqual(self.call("GET", f"/v1/auth/callback/github?code=for-9&state={session['session']}")[0], 409)
        self.assertEqual(self.call("GET", "/v1/auth/callback/github?code=for-7&state=unknown")[0], 410)

    def test_sessions_expire_after_ten_minutes(self):
        session = self.start()
        self.now += 601
        self.refused(self.poll(session), 410)
        self.refused(self.call("GET", f"/v1/auth/sessions/{session['session']}/go"), 410)
        self.assertEqual(self.call("GET", f"/v1/auth/callback/github?code=for-7&state={session['session']}")[0], 410)
        self.start()
        self.assertEqual(self.rows("sessions"), 1, "starting a sign-in clears out the expired ones")

    def test_handles_cannot_be_taken_without_signing_in_here(self):
        self.refused(self.service.handle("POST", "/v1/installs", {}, b'{"handle":"ada"}'), 403)

    def test_unknown_and_unconfigured_providers(self):
        self.refused(self.call("POST", "/v1/auth/sessions", {"provider": "gitlab"}), 400)
        self.refused(self.call("POST", "/v1/auth/sessions", {"provider": "github", "x": 1}), 400)
        bare = kb.Service(self.address, clock=lambda: self.now)
        self.refused(bare.handle("POST", "/v1/auth/sessions", {}, b'{"provider":"github"}'), 503)


class OnTheWebsite(SigningIn):
    """Signing in on the website, to look at a board: a cookie, and nothing made."""

    def web(self, method, path, cookies=None):
        headers = {"Cookie": "; ".join(f"{k}={v}" for k, v in cookies.items())} if cookies else {}
        return self.service.handle(method, path, headers, b"")

    @staticmethod
    def jar(redirect, into=None):
        """The cookies a browser would hold after this answer."""
        jar = dict(into or {})
        for cookie in redirect.cookies:
            name, _, value = cookie.split(";")[0].partition("=")
            if "Max-Age=0;" in cookie:
                jar.pop(name, None)
            else:
                jar[name] = value
        return jar

    def web_sign_in(self, account="7", provider="github"):
        status, away = self.web("GET", f"/v1/auth/web/{provider}")
        self.assertEqual(status, 302)
        jar = self.jar(away)
        state = away.url.split("state=")[1].split("&")[0]
        status, back = self.web("GET", f"/v1/auth/callback/{provider}?code=for-{account}&state={state}", jar)
        self.assertEqual(status, 302)
        return back, self.jar(back, jar)

    def test_someone_with_a_handle_signs_in_and_reads_their_organisation(self):
        ada, bob = self.sign_in("ada", "7"), self.sign_in("bob", "8")
        code = self.ok(ada.call("POST", "/v1/orgs", {"name": "Flam"}), 201)["code"]
        self.assertEqual(self.ok(self.web("GET", "/v1/web/me")), {"signed_in": False, "providers": ["github", "google"]})
        back, jar = self.web_sign_in("7")
        self.assertEqual(back.url, "/board?signin=done")
        self.assertEqual(set(jar), {"flurry_web"})
        for cookie in back.cookies:
            self.assertIn("HttpOnly; SameSite=Lax; Secure", cookie)
        me = self.ok(self.web("GET", "/v1/web/me", jar))
        self.assertEqual((me["signed_in"], me["handle"]), (True, "ada"))
        self.assertIn({"code": code, "name": "Flam", "org": True, "role": "admin"}, me["boards"])
        view = self.ok(self.web("GET", f"/v1/web/boards/{code}?month=2026-12", jar))
        self.assertEqual((view["board"]["name"], view["you"]["handle"]), ("Flam", "ada"))
        # Not a member, waiting to be let in, or not signed in: no ranking.
        _, other = self.web_sign_in("8")
        self.assertEqual(self.web("GET", f"/v1/web/boards/{code}", other)[0], 403)
        self.ok(bob.call("POST", f"/v1/boards/{code}/join"))
        self.assertEqual(self.web("GET", f"/v1/web/boards/{code}", other)[0], 403)
        self.assertEqual(self.web("GET", f"/v1/web/boards/{code}")[0], 401)
        self.assertEqual(self.web("GET", f"/v1/web/boards/{code}", {"flurry_web": "made-up"})[0], 401)
        # The cookie reads; it does not act for the app.
        self.assertEqual(self.web("GET", "/v1/me", jar)[0], 401)
        self.assertEqual(self.web("POST", f"/v1/boards/{code}/join", jar)[0], 401)

    def test_a_member_reads_their_organisations_stats_and_nobody_else_does(self):
        ada, bob, cyd = self.sign_in("ada", "7"), self.sign_in("bob", "8"), self.sign_in("cyd", "9")
        code = self.ok(ada.call("POST", "/v1/orgs", {"name": "Flam"}), 201)["code"]
        self.ok(bob.call("POST", f"/v1/boards/{code}/join"))
        self.ok(ada.call("POST", f"/v1/orgs/{code}/members", {"action": "allow", "handles": ["bob"]}))
        self.ok(cyd.call("POST", f"/v1/boards/{code}/join"))
        for person in (ada, bob, cyd):
            self.ok(person.call("PUT", "/v1/days/2026-12-07", {"modes": {"prose": mode()}, "goal_met": False}))
        _, jar = self.web_sign_in("7")
        org = self.ok(self.web("GET", f"/v1/web/stats/{code}?week=2026-W50", jar))
        world = self.ok(self.web("GET", "/v1/public/stats?week=2026-W50"))
        # Two people in the organisation, three in the world; the same shape of answer.
        self.assertEqual((org["typists"], world["typists"]), (2, 3))
        self.assertEqual(set(org), set(world))
        # Still waiting to be let in, not signed in, or a board that does not exist: nothing.
        _, waiting = self.web_sign_in("9")
        self.assertEqual(self.web("GET", f"/v1/web/stats/{code}", waiting)[0], 403)
        self.assertEqual(self.web("GET", f"/v1/web/stats/{code}")[0], 401)
        self.assertEqual(self.web("GET", "/v1/web/stats/zzzzzzzz", jar)[0], 404)

    def test_the_site_counts_what_is_used_and_only_an_owner_reads_the_counts(self):
        def hit(page, event):
            return self.service.handle("POST", "/v1/public/hit", {}, json.dumps({"page": page, "event": event}).encode())

        for page, event in [("/", "view"), ("/", "view"), ("/", "visit"), ("/board", "view"), ("/board", "click:tab-voice_saved"),
                            ("/board", "click:tab-voice_saved"), ("/", "click:to:/guide#install")]:
            self.assertEqual(hit(page, event), (200, {}))
        # Nothing but this site's pages and plain event names: no free text gets stored.
        for page, event in [("/secret", "view"), ("/", "click:" + "a" * 61), ("/", "click:Hello World"), ("/", "typed:password"),
                            ("/", ""), ("/", 7), ("https://evil.example", "view")]:
            self.assertEqual(hit(page, event)[0], 400, (page, event))
        self.assertEqual(self.service.handle("POST", "/v1/public/hit", {}, b'{"page":"/","event":"view","who":"me"}')[0], 400)
        # The counts are for the people who run the site.
        self.sign_in("ada", "7")
        self.sign_in("bob", "8")
        self.service.owners = {"ada"}
        self.assertEqual(self.web("GET", "/v1/web/analytics")[0], 401)
        _, bob = self.web_sign_in("8")
        self.assertEqual(self.web("GET", "/v1/web/analytics", bob)[0], 403)
        _, ada = self.web_sign_in("7")
        answer = self.ok(self.web("GET", "/v1/web/analytics?days=7", ada))
        counts = {(h["page"], h["event"]): h["n"] for h in answer["hits"]}
        self.assertEqual(counts, {("/", "view"): 2, ("/", "visit"): 1, ("/board", "view"): 1, ("/board", "click:tab-voice_saved"): 2,
                                  ("/", "click:to:/guide#install"): 1})
        self.assertEqual(set(answer["hits"][0]), {"day", "page", "event", "n"})
        # Sign-ups by day, over all time. Someone from before the day was kept is placed on the
        # first day they sent, marked as a guess; with no day sent either, they are counted apart.
        today = self.service.today()
        self.assertEqual(answer["signups"], {"total": 2, "unknown": 0, "by_day": [{"day": today, "n": 2, "guessed": 0}]})
        store = self.service.open()
        try:
            store.begin()
            store.add_install("old-1", "oldie", "s")
            store.add_install("old-2", "silent", "s")
            store.put_day("old-1", "2026-11-03", False, None, {"prose": mode()})
            store.put_day("old-1", "2026-11-09", False, None, {"prose": mode()})
            store.commit()
        finally:
            store.close()
        signups = self.ok(self.web("GET", "/v1/web/analytics?days=7", ada))["signups"]
        self.assertEqual(signups, {"total": 4, "unknown": 1, "by_day": [
            {"day": "2026-11-03", "n": 1, "guessed": 1}, {"day": today, "n": 2, "guessed": 0}]})
        # A day holds a fixed number of different names; past that, only known ones are counted.
        store = self.service.open()
        try:
            store.begin()
            for i in range(700):
                store.add_hit("2026-12-08", "/", f"click:made-up-{i}", 600)
            store.add_hit("2026-12-08", "/", "click:made-up-0", 600)
            store.commit()
            kept = [h for h in store.hits("2026-12-08") if h["day"] == "2026-12-08"]
        finally:
            store.close()
        self.assertEqual(len(kept), 600)
        self.assertEqual(next(h["n"] for h in kept if h["event"] == "click:made-up-0"), 2)

    def test_an_account_flurry_has_never_seen_is_sent_to_install_and_nothing_is_made(self):
        before = self.rows("installs")
        back, jar = self.web_sign_in("99")
        self.assertEqual(back.url, "/board?signin=new")
        self.assertEqual(jar, {})
        self.assertEqual(self.rows("installs"), before)
        self.assertFalse(self.ok(self.web("GET", "/v1/web/me", jar))["signed_in"])

    def test_the_browser_that_comes_back_must_be_the_one_that_left(self):
        self.sign_in("ada", "7")
        _, away = self.web("GET", "/v1/auth/web/github")
        state = away.url.split("state=")[1].split("&")[0]
        # Someone else's browser, sent the link: no cookie, no sign-in.
        status, back = self.web("GET", f"/v1/auth/callback/github?code=for-7&state={state}")
        self.assertEqual((status, back.url), (302, "/board?signin=failed"))
        self.assertFalse(any(c.startswith("flurry_web=") and "Max-Age=0" not in c for c in back.cookies))
        # And the same sign-in cannot be tried again.
        status, page = self.web("GET", f"/v1/auth/callback/github?code=for-7&state={state}", self.jar(away))
        self.assertEqual(status, 410)
        # Cancelled at the provider.
        _, away = self.web("GET", "/v1/auth/web/github")
        state = away.url.split("state=")[1].split("&")[0]
        self.assertEqual(self.web("GET", f"/v1/auth/callback/github?state={state}", self.jar(away))[1].url, "/board?signin=failed")

    def test_a_website_sign_in_cannot_be_finished_as_an_app_sign_in(self):
        _, away = self.web("GET", "/v1/auth/web/github")
        state = away.url.split("state=")[1].split("&")[0]
        token = self.jar(away)["flurry_signin"]
        self.assertEqual(self.ok(self.call("GET", f"/v1/auth/sessions/{state}", token=token)), {"status": "pending"})
        status, _ = self.call("POST", f"/v1/auth/sessions/{state}/register", {"handle": "mallory"}, token=token)
        self.assertNotEqual(status, 201)
        self.assertEqual(self.rows("installs"), 0)

    def test_signing_out_and_deleting_the_account_end_it(self):
        ada = self.sign_in("ada", "7")
        _, jar = self.web_sign_in("7")
        _, second = self.web_sign_in("7")
        status, back = self.web("POST", "/v1/web/signout", jar)
        self.assertEqual((status, back.url), (303, "/board"))
        self.assertEqual(self.jar(back, jar), {})
        self.assertFalse(self.ok(self.web("GET", "/v1/web/me", jar))["signed_in"])
        self.assertTrue(self.ok(self.web("GET", "/v1/web/me", second))["signed_in"])
        self.ok(ada.call("DELETE", "/v1/me"))
        self.assertFalse(self.ok(self.web("GET", "/v1/web/me", second))["signed_in"])

    def test_a_sign_in_begun_at_another_address_is_carried_over_and_handed_back(self):
        """The site answers at a second address. GitHub and Google return people to the main one
        alone, so the trip is made from there and the sign-in is handed back to where it began."""
        self.service.also_at = {"https://flurry.example.dev"}
        other = {"Host": "flurry.example.dev"}
        ada = self.sign_in("ada", "7")

        def at(method, path, cookies=None, host=None):
            headers = dict(host or {})
            if cookies:
                headers["Cookie"] = "; ".join(f"{k}={v}" for k, v in cookies.items())
            return self.service.handle(method, path, headers, b"")

        # 1. At the other address: a secret stays in that browser, its hash goes to the main address.
        status, hop = at("GET", "/v1/auth/web/github", host=other)
        self.assertEqual(status, 302)
        self.assertTrue(hop.url.startswith("https://boards.example/v1/auth/web/github?back=https%3A%2F%2Fflurry.example.dev&bind="))
        there = self.jar(hop)
        self.assertEqual(set(there), {"flurry_handoff"})
        self.assertNotIn(there["flurry_handoff"], hop.url)
        # 2. At the main address: off to the provider, with the main address to come back to.
        status, away = at("GET", hop.url.replace("https://boards.example", ""))
        self.assertIn("redirect_uri=https://boards.example/v1/auth/callback/github", away.url)
        here = self.jar(away)
        state = away.url.split("state=")[1].split("&")[0]
        # 3. Back at the main address: no cookie is set here; a one-time code goes to the other address.
        status, back = at("GET", f"/v1/auth/callback/github?code=for-7&state={state}", here)
        self.assertTrue(back.url.startswith("https://flurry.example.dev/v1/auth/web/finish?code="))
        self.assertFalse(any(c.startswith("flurry_web=") for c in back.cookies))
        finish = back.url.replace("https://flurry.example.dev", "")
        # Someone else's browser with the same link gets nothing, and the code is spent.
        status, stolen = at("GET", finish, host=other)
        self.assertEqual(stolen.url, "/board?signin=failed")
        self.assertFalse(any(c.startswith("flurry_web=") and "Max-Age=0" not in c for c in stolen.cookies))
        status, again = at("GET", finish, there, host=other)
        self.assertEqual(again.url, "/board?signin=failed")
        # The whole trip again, finished by the browser that began it.
        _, hop = at("GET", "/v1/auth/web/github", host=other)
        there = self.jar(hop)
        _, away = at("GET", hop.url.replace("https://boards.example", ""))
        state = away.url.split("state=")[1].split("&")[0]
        _, back = at("GET", f"/v1/auth/callback/github?code=for-7&state={state}", self.jar(away))
        status, done = at("GET", back.url.replace("https://flurry.example.dev", ""), there, host=other)
        self.assertEqual((status, done.url), (302, "/board?signin=done"))
        signed = self.jar(done, there)
        self.assertEqual(set(signed), {"flurry_web"})
        self.assertEqual(self.ok(at("GET", "/v1/web/me", signed, host=other))["handle"], "ada")
        # A code runs out in a minute.
        _, hop = at("GET", "/v1/auth/web/github", host=other)
        there = self.jar(hop)
        _, away = at("GET", hop.url.replace("https://boards.example", ""))
        state = away.url.split("state=")[1].split("&")[0]
        _, back = at("GET", f"/v1/auth/callback/github?code=for-7&state={state}", self.jar(away))
        self.now += 61
        self.assertEqual(at("GET", back.url.replace("https://flurry.example.dev", ""), there, host=other)[1].url, "/board?signin=failed")
        # An account Flurry has never seen is sent back to the address it began at, to install.
        _, hop = at("GET", "/v1/auth/web/github", host=other)
        _, away = at("GET", hop.url.replace("https://boards.example", ""))
        state = away.url.split("state=")[1].split("&")[0]
        _, back = at("GET", f"/v1/auth/callback/github?code=for-99&state={state}", self.jar(away))
        self.assertEqual(back.url, "https://flurry.example.dev/board?signin=new")
        # Nobody can name an address of their own to be sent back to, nor use the code as an app sign-in.
        self.assertEqual(at("GET", "/v1/auth/web/github?back=https%3A%2F%2Fevil.example&bind=" + "a" * 64)[0], 400)
        self.assertEqual(at("GET", "/v1/auth/web/github?back=https%3A%2F%2Fflurry.example.dev&bind=short")[0], 400)

    def test_the_cookie_runs_out(self):
        self.sign_in("ada", "7")
        _, jar = self.web_sign_in("7")
        self.now += 31 * 24 * 3600
        self.assertFalse(self.ok(self.web("GET", "/v1/web/me", jar))["signed_in"])


class Providers(unittest.TestCase):
    def test_github_reads_only_the_account_number(self):
        asked = []

        def fetch(url, data=None, headers=None):
            asked.append((url, data, headers))
            return {"access_token": "t"} if data else {"id": 42, "login": "ada", "email": "ada@example.org"}

        github = kb.GitHub("cid", "secret", fetch)
        self.assertEqual(github.account("code", "https://b/cb"), "github:42")
        self.assertEqual(asked[0][1]["client_secret"], "secret")
        self.assertEqual(asked[1][2], {"Authorization": "Bearer t"})
        self.assertNotIn("scope", github.authorize_url("s", "https://b/cb"))
        with self.assertRaises(kb.SignInError):
            kb.GitHub("cid", "secret", lambda *a, **k: {"error": "bad_verification_code"}).account("code", "u")

    def test_google_asks_for_the_profile_and_checks_who_the_token_is_for(self):
        def token(claims):
            body = kb.base64.urlsafe_b64encode(json.dumps(claims).encode()).decode().rstrip("=")
            return {"id_token": f"h.{body}.s"}

        good = {"iss": "https://accounts.google.com", "aud": "cid", "sub": "1234567890", "email": "ada@example.org"}
        self.assertEqual(kb.Google("cid", "secret", lambda *a, **k: token(good)).account("code", "u"), "google:1234567890")
        self.assertIn("scope=openid+profile&", kb.Google("cid", "secret").authorize_url("s", "https://b/cb") + "&")
        # The picture's address is kept only when it is on Google's image host; the name and email never are.
        photo = "https://lh3.googleusercontent.com/a/ACg8ocJx_abc-DEF=s96-c"
        with_photo = {**good, "name": "Ada L", "picture": photo}
        self.assertEqual(kb.Google("cid", "secret", lambda *a, **k: token(with_photo)).identity("code", "u"), ("google:1234567890", photo))
        elsewhere = {**good, "picture": "https://evil.example/a.png"}
        self.assertEqual(kb.Google("cid", "secret", lambda *a, **k: token(elsewhere)).identity("code", "u"), ("google:1234567890", None))
        self.assertEqual(kb.Google("cid", "secret", lambda *a, **k: token(good)).identity("code", "u"), ("google:1234567890", None))
        for bad in ({**good, "aud": "other"}, {**good, "iss": "https://evil.example"}, {**good, "sub": "x y"}):
            with self.assertRaises(kb.SignInError):
                kb.Google("cid", "secret", lambda *a, **k: token(bad)).account("code", "u")
        with self.assertRaises(kb.SignInError):
            kb.Google("cid", "secret", lambda *a, **k: {"error": "invalid_grant"}).account("code", "u")

    def test_only_fully_configured_providers_are_offered(self):
        self.assertEqual(set(kb.providers_from({"GITHUB_CLIENT_ID": "a", "GITHUB_CLIENT_SECRET": "b", "GOOGLE_CLIENT_ID": "c"})), {"github"})
        self.assertEqual(kb.providers_from({}), {})


class OverHTTP(unittest.TestCase):
    """The same service behind a real socket on localhost."""

    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        service = kb.Service(os.path.join(self.directory.name, "boards.sqlite"))
        self.server = ThreadingHTTPServer(("127.0.0.1", 0), kb.make_handler(service))
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.port = self.server.server_address[1]

    def tearDown(self):
        self.server.shutdown()
        self.server.server_close()
        self.directory.cleanup()

    def request(self, method, path, body=b"", headers=None):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            connection.request(method, path, body=body, headers=headers or {})
            response = connection.getresponse()
            return response.status, json.loads(response.read())
        finally:
            connection.close()

    def test_register_sign_and_read(self):
        status, credentials = self.request("POST", "/v1/installs", b'{"handle":"ada"}')
        self.assertEqual(status, 201)
        timestamp = str(int(kb.time.time()))
        path = "/v1/me"
        headers = {
            "X-Flurry-Install": credentials["install_id"], "X-Flurry-Timestamp": timestamp,
            "X-Flurry-Signature": kb.sign(credentials["secret"], "GET", path, timestamp, b""),
        }
        self.assertEqual(self.request("GET", path, headers=headers), (200, {"handle": "ada", "hidden": False, "picture": True, "boards": []}))
        headers["X-Flurry-Signature"] = "0" * 64
        self.assertEqual(self.request("GET", path, headers=headers)[0], 401)

    def test_body_of_48_kb_or_more_is_refused(self):
        # Room for a fortnight of days in one request, and no more.
        status, body = self.request("POST", "/v1/installs", b" " * (48 * 1024))
        self.assertEqual(status, 413)
        status, _ = self.request("POST", "/v1/installs", b'{"handle":"ada"}' + b" " * 40000)
        self.assertEqual(status, 201)

    def test_unknown_paths_and_unsigned_requests(self):
        self.assertEqual(self.request("GET", "/nope")[0], 404)
        self.assertEqual(self.request("POST", "/")[0], 404)
        self.assertEqual(self.request("GET", "/v1/boards/global")[0], 401)


class PageAndCaching(OverHTTP):
    def raw(self, path):
        connection = http.client.HTTPConnection("127.0.0.1", self.port, timeout=5)
        try:
            connection.request("GET", path)
            response = connection.getresponse()
            return response.status, dict(response.getheaders()), response.read()
        finally:
            connection.close()

    PAGE_FILES = ("/", "/board", "/stats", "/privacy", "/guide", "/help/permission")

    def test_the_page_is_served_at_the_root(self):
        status, headers, body = self.raw("/")
        self.assertEqual(status, 200)
        self.assertTrue(headers["Content-Type"].startswith("text/html"))
        self.assertIn(b"How fast do you type", body)
        self.assertIn(b'id="board"', body)       # old /#board links still land on the board strip
        self.assertIn(b'id="how"', body)
        self.assertIn(b'id="join"', body)
        self.assertIn("/v1/public/global", self.raw("/home.js")[2].decode())

    def test_the_board_page_is_served_at_board(self):
        status, headers, body = self.raw("/board")
        self.assertEqual(status, 200)
        self.assertTrue(headers["Content-Type"].startswith("text/html"))
        self.assertIn(b"<title>Flurry \xc2\xb7 The leaderboard</title>", body)
        self.assertIn(b'href="/stats"', body)     # the stats page is linked from the board
        self.assertIn("/v1/public/global", self.raw("/board.js")[2].decode())
        self.assertEqual(self.raw("/board/")[0], 404)
        self.assertEqual(self.raw("/board.html")[0], 404)

    def test_the_stats_page_is_served_at_stats_and_stats_html(self):
        for path in ("/stats", "/stats.html"):
            status, headers, body = self.raw(path)
            self.assertEqual(status, 200, path)
            self.assertTrue(headers["Content-Type"].startswith("text/html"), path)
            self.assertIn(b"<title>Flurry \xc2\xb7 Stats</title>", body)
        self.assertIn("/v1/public/stats", self.raw("/stats.js")[2].decode())
        self.assertEqual(self.raw("/stats/")[0], 404)
        self.assertEqual(self.raw("/stats.html/x")[0], 404)

    def test_the_privacy_guide_and_permission_pages_are_served(self):
        pages = {"/privacy": b"The rules Flurry keeps.", "/guide": b"Setup in <i>three steps", "/help/permission": b"Turning on Input Monitoring"}
        for path, heading in pages.items():
            status, headers, body = self.raw(path)
            self.assertEqual(status, 200, path)
            self.assertTrue(headers["Content-Type"].startswith("text/html"), path)
            self.assertIn(heading, body, path)
            self.assertEqual(self.raw(path + "/")[0], 404, path)
        self.assertEqual(self.raw("/help")[0], 404)
        self.assertEqual(self.raw("/help/other")[0], 404)
        self.assertEqual(self.raw("/privacy.html")[0], 404)

    def test_every_page_has_the_same_navigation_and_the_basics(self):
        for path in self.PAGE_FILES:
            body = self.raw(path)[2]
            for link in (b'href="/board"', b'href="/stats"', b'href="/#how"', b'href="/guide"', b'href="/help/permission"', b'href="/privacy"', b'role="switch"',
                         b"github.com/prnvyellayi/flurry", b'rel="icon"', b'name="description"', b"<title>"):
                self.assertIn(link, body, (path, link))
            self.assertEqual(body.count(b"<h1"), 1, path)
            self.assertIn(b'href="/guide#install"' if path != "/guide" else b'href="#install"', body, path)  # every Install button goes to the guide

    def test_the_pages_load_nothing_from_another_host_and_have_nothing_inline(self):
        for path in self.PAGE_FILES + ("/site.css", "/site.js", "/theme.js", "/intro.js", "/home.js", "/board.js", "/stats.js"):
            text = self.raw(path)[2].decode()
            self.assertNotRegex(text, r"(?i)(src|href)=[\"']https?://(?!github\.com/prnvyellayi)", path)
            self.assertNotRegex(text, r"(?i)url\(\s*[\"']?(https?:)?//", path)
            self.assertNotIn("@import", text, path)
            if path in self.PAGE_FILES:
                self.assertNotRegex(text, r"<script(?![^>]*\ssrc=)", path)          # no inline script
                self.assertNotRegex(text, r"(?i)\son[a-z]+\s*=", path)             # no inline handlers
                self.assertNotRegex(text, r"(?i)<style|\sstyle=", path)             # no inline style
                self.assertNotRegex(text, r"(?i)practice\.sh|counts\.md|modes\.ts|board\.(ts|json)", path)

    def test_the_stylesheet_and_scripts_are_served_with_their_types(self):
        types = {"/site.css": "text/css", "/site.js": "text/javascript", "/theme.js": "text/javascript", "/intro.js": "text/javascript",
                 "/home.js": "text/javascript", "/board.js": "text/javascript", "/stats.js": "text/javascript"}
        for path, kind in types.items():
            status, headers, body = self.raw(path)
            self.assertEqual(status, 200, path)
            self.assertTrue(headers["Content-Type"].startswith(kind), path)
            self.assertEqual(headers["X-Content-Type-Options"], "nosniff", path)
            self.assertTrue(body, path)
        for path in ("/site.css/", "/server.js", "/flurry_boards.py", "/../flurry_boards.py", "/api/index.py", "/site.js.map"):
            self.assertEqual(self.raw(path)[0], 404, path)

    def test_security_headers_are_on_every_page(self):
        for path in self.PAGE_FILES + ("/site.css", "/fonts/hanken-grotesk.woff2"):
            headers = self.raw(path)[1]
            self.assertEqual(headers["X-Content-Type-Options"], "nosniff", path)
            self.assertEqual(headers["X-Frame-Options"], "DENY", path)
            self.assertEqual(headers["Referrer-Policy"], "no-referrer", path)

    def test_no_file_style_names_on_the_site(self):
        for path in self.PAGE_FILES + ("/home.js",):
            text = self.raw(path)[2].decode()
            for name in ("counts.md", "modes.ts", "board.json", "practice.sh", "board.ts", "EXPLORER", "open a file"):
                self.assertNotIn(name, text, (path, name))
        home = self.raw("/")[2].decode()
        for entry in ("counts", "modes", "board", "practice", "// rules", "// each one is a rule"):
            self.assertIn(entry, home)

    def test_vercel_routes_every_page(self):
        with open(os.path.join(os.path.dirname(__file__), "..", "vercel.json")) as f:
            rewrites = {r["source"]: r["destination"] for r in json.load(f)["rewrites"]}
        for source, destination in (("/board", "/board.html"), ("/guide", "/guide.html"), ("/privacy", "/privacy.html"),
                                    ("/stats", "/stats.html"), ("/help/permission", "/help-permission.html")):
            self.assertEqual(rewrites.get(source), destination)
            self.assertTrue(os.path.isfile(os.path.join(os.path.dirname(__file__), "..", "public", destination.lstrip("/"))))

    def test_the_favicon_is_served_as_svg(self):
        status, headers, body = self.raw("/favicon.svg")
        self.assertEqual(status, 200)
        self.assertEqual(headers["Content-Type"], "image/svg+xml")
        self.assertIn(b"<svg", body)

    def test_environment_files_are_never_served(self):
        for path in ("/.env.local", "/.env", "/../.env.local", "/%2e%2e/.env.local", "/fonts/../.env.local"):
            status, _, body = self.raw(path)
            self.assertEqual(status, 404, path)

    def test_fonts_are_served_when_the_page_is(self):
        status, headers, body = self.raw("/fonts/hanken-grotesk.woff2")
        self.assertEqual(status, 200)
        self.assertEqual(headers["Content-Type"], "font/woff2")
        self.assertIn("max-age=31536000", headers["Cache-Control"])
        self.assertEqual(body[:4], b"wOF2")

    def test_nothing_but_woff2_fonts_is_served(self):
        for path in ("/fonts/../flurry_boards.py", "/fonts/%2e%2e/flurry_boards.py", "/fonts/OFL-HankenGrotesk.txt",
                     "/fonts/missing.woff2", "/fonts/", "/fonts/..%2fflurry_boards.py"):
            status, headers, body = self.raw(path)
            self.assertEqual(status, 404, path)
            self.assertNotIn(b"def make_handler", body, path)

    def test_only_the_public_board_may_be_cached(self):
        status, headers, _ = self.raw("/v1/public/global")
        self.assertEqual(status, 200)
        self.assertIn("s-maxage", headers["Cache-Control"])
        self.assertEqual(self.raw("/v1/public/global?mode=nope")[1]["Cache-Control"], "no-store")
        status, headers, _ = self.raw("/v1/public/stats")
        self.assertEqual(status, 200)
        self.assertIn("s-maxage", headers["Cache-Control"])
        self.assertEqual(self.raw("/v1/public/stats?week=nope")[1]["Cache-Control"], "no-store")
        self.assertEqual(self.raw("/v1/me")[1]["Cache-Control"], "no-store")


class BehindVercel(unittest.TestCase):
    """`api/index.py` puts back the path the caller signed."""

    @classmethod
    def setUpClass(cls):
        sys.path.insert(0, os.path.join(os.path.dirname(__file__), "..", "api"))
        saved = os.environ.pop("MONGODB_URI", None)
        try:
            import index
        finally:
            if saved is not None:
                os.environ["MONGODB_URI"] = saved
        cls.index = index

    def test_the_signed_path_is_restored(self):
        restore = self.index.original_target
        self.assertEqual(restore("/api/index?flurry_path=me"), "/v1/me")
        self.assertEqual(restore("/api/index?flurry_path=boards%2Fglobal&week=2026-W50&mode=all"),
                         "/v1/boards/global?week=2026-W50&mode=all")
        self.assertEqual(restore("/api/index?week=2026-W50&mode=all&flurry_path=boards/global"),
                         "/v1/boards/global?week=2026-W50&mode=all")
        self.assertEqual(restore("/api/index?a=%2F&b=x%20y&flurry_path=days%2F2026-12-07"), "/v1/days/2026-12-07?a=%2F&b=x%20y")
        self.assertEqual(restore("/v1/me?x=1"), "/v1/me?x=1")
        # As Vercel really sends it: the route's value a second time, as `path`.
        self.assertEqual(restore("/api/index?flurry_path=boards%2Fglobal&week=2026-W50&metric=speed&path=boards%2Fglobal"),
                         "/v1/boards/global?week=2026-W50&metric=speed")
        self.assertEqual(restore("/api/index?flurry_path=me&path=me"), "/v1/me")
        self.assertEqual(restore("/api/index?flurry_path=me&path=other"), "/v1/me?path=other")

    def test_without_a_database_it_says_so(self):
        self.assertEqual(self.index.service().handle("GET", "/v1/me", {}, b"")[0], 503)


if __name__ == "__main__":
    unittest.main()
