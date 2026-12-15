#!/usr/bin/env python3
"""Paxclip relay tests: opaque store, quota, TTL, acknowledgement and pairing token relay.

The server never decrypts anything, so these tests treat every payload as an opaque blob and check
the parts the server is actually responsible for: identifiers, quotas, TTL, delivery and cleanup.
"""

from __future__ import annotations

import http.client
import json
import tempfile
import time
import unittest
from pathlib import Path
from threading import Thread
from typing import Any, Dict, Optional, Tuple

import clipman_server

TRANSFER_ID = "0123456789abcdef0123456789abcdef"
SECOND_TRANSFER_ID = "fedcba9876543210fedcba9876543210"
THIRD_TRANSFER_ID = "00112233445566778899aabbccddeeff"
SENDER = "did:clipman:cert:" + "a" * 32
TARGET = "did:clipman:cert:" + "b" * 32
OTHER_TARGET = "did:clipman:cert:" + "c" * 32
STRANGER = "did:clipman:cert:" + "d" * 32
PIN = "e" * 64
EPHEMERAL_PUB = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8gISIjJCUmJygpKissLS4vMDEyMzQ1Njc4OTo7PD0+P0A="
WRAPPED_CEK = "AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="
ENCRYPTED_META = "AAcOFRwjKjE4P0ZNVFtiaXB3foWMk5qhqK+2vcTL0tng5+71/AMKERgfJi00O0JJUFdeZWxzeoGIj5adpKuyucDHztXc4+rx+P8GDRQbIikwNz5FTFNaYWhvdn2Ei5KZoKeutbzDytHY3+bt9PsCCRAXHiUsMzpB"


class RelayTestBase(unittest.TestCase):
    relay_enabled = True

    def setUp(self) -> None:
        self.temp = tempfile.TemporaryDirectory()
        self.root = Path(self.temp.name)
        self.config_path = self.root / "settings.json"
        settings, _ = clipman_server.load_settings(self.config_path)
        settings["DatabasePath"] = str(self.root / "data" / "clipvault-history.clipdb")
        settings["LogPath"] = str(self.root / "logs" / "clipvault-server.log")
        settings["RelayEnabled"] = self.relay_enabled
        settings["RelayMaxTotalBytes"] = 1024 * 1024
        settings["RelayMaxChunkBytes"] = 4096
        settings["RelayEventsWaitMaxSeconds"] = 2
        settings["RelaySweepIntervalSeconds"] = 5
        clipman_server.save_settings(self.config_path, settings)
        self.settings = settings
        self.server = clipman_server.ThreadingServer(("127.0.0.1", 0), clipman_server.Handler)
        self.settings["Port"] = self.server.server_port
        self.server.settings = self.settings
        self.server.config_path = self.config_path
        self.thread = Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()

    def tearDown(self) -> None:
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=5)
        self.temp.cleanup()

    # -- request helpers -------------------------------------------------------------------

    def request(self, method: str, path: str, body: Optional[bytes] = None,
                headers: Optional[Dict[str, str]] = None) -> Tuple[int, bytes, Dict[str, str]]:
        connection = http.client.HTTPConnection("127.0.0.1", self.server.server_port, timeout=15)
        merged = {"Authorization": "Bearer " + str(self.settings["AuthToken"])}
        merged.update(headers or {})
        try:
            connection.request(method, path, body=body, headers=merged)
            response = connection.getresponse()
            payload = response.read()
            return response.status, payload, dict(response.getheaders())
        finally:
            connection.close()

    def post_json(self, path: str, value: Dict[str, Any], headers: Optional[Dict[str, str]] = None) -> Tuple[int, Any]:
        status, payload, _ = self.request("POST", path, json.dumps(value).encode("utf-8"),
                                         {"Content-Type": "application/json"}) if headers is None else \
            self.request("POST", path, json.dumps(value).encode("utf-8"),
                         {**{"Content-Type": "application/json"}, **headers})
        return status, self.decode(status, payload)

    def get_json(self, path: str, headers: Optional[Dict[str, str]] = None) -> Tuple[int, Any]:
        status, payload, _ = self.request("GET", path, headers=headers)
        return status, self.decode(status, payload)

    @staticmethod
    def decode(status: int, payload: bytes) -> Any:
        if not payload:
            return None
        try:
            return json.loads(payload.decode("utf-8"))
        except ValueError:
            return payload

    def envelope(self, transfer_id: str = TRANSFER_ID, targets: Optional[list] = None,
                 sender: str = SENDER, ttl_hours: int = 24, total_bytes: int = 1024) -> Dict[str, Any]:
        target_ids = targets if targets is not None else [TARGET]
        return {
            "transfer_id": transfer_id,
            "clip_id": transfer_id,
            "sender_device_id": sender,
            "target_device_ids": target_ids,
            "recipients": [
                {"device_id": device, "wrapped_cek_b64": WRAPPED_CEK, "ephemeral_pub_b64": EPHEMERAL_PUB}
                for device in target_ids
            ],
            "encrypted_meta_b64": ENCRYPTED_META,
            "mode": "on_demand",
            "total_bytes": total_bytes,
            "ttl_hours": ttl_hours,
        }

    def create_transfer(self, **kwargs: Any) -> Tuple[int, Any]:
        return self.post_json("/api/v2/relay/envelopes", self.envelope(**kwargs))

    def events(self, device: str, since: int = 0, wait: int = 0) -> Tuple[int, Any]:
        return self.get_json(f"/api/v2/relay/events?device_id={device}&since={since}&wait={wait}")

    def put_chunk(self, transfer_id: str, entry: int, index: int, data: bytes,
                  device: str = SENDER) -> Tuple[int, Any]:
        status, payload, _ = self.request(
            "PUT", f"/api/v2/relay/transfers/{transfer_id}/chunks/{entry}/{index}", data,
            {"Content-Type": "application/octet-stream", "X-Paxclip-Device": device})
        return status, self.decode(status, payload)

    def relay_root(self) -> Path:
        return Path(str(self.settings["DatabasePath"])).parent / "Relay"


class RelayDisabledTests(RelayTestBase):
    relay_enabled = False

    def test_every_relay_endpoint_is_absent_while_disabled(self) -> None:
        status, body = self.get_json(f"/api/v2/relay/events?device_id={TARGET}&since=0")
        self.assertEqual(404, status)
        status, _ = self.create_transfer()
        self.assertEqual(404, status)
        self.assertFalse(self.relay_root().exists(), "A disabled relay must not create its root.")

    def test_health_reports_relay_as_disabled(self) -> None:
        status, body = self.get_json("/api/v1/health")
        self.assertEqual(200, status)
        self.assertFalse(body["RelayEnabled"])
        self.assertEqual(0, body["RelayUsedBytes"])
        self.assertGreater(body["RelayMaxTotalBytes"], 0)
        self.assertGreaterEqual(body["RelayDefaultTtlHours"], 1)
        self.assertGreater(body["RelayMaxChunkBytes"], 0)


class RelayEnvelopeTests(RelayTestBase):
    def test_health_advertises_relay_capabilities(self) -> None:
        status, body = self.get_json("/api/v1/health")
        self.assertEqual(200, status)
        self.assertTrue(body["RelayEnabled"])
        self.assertEqual(1024 * 1024, body["RelayMaxTotalBytes"])
        self.assertEqual(4096, body["RelayMaxChunkBytes"])
        self.assertEqual(24, body["RelayDefaultTtlHours"])
        # Existing health fields stay untouched for deployed clients.
        for key in ("Status", "Version", "ListenPrefix", "TlsEnabled", "MaxBackups", "Runtime"):
            self.assertIn(key, body)

    def test_an_envelope_reaches_only_its_targets(self) -> None:
        status, body = self.create_transfer()
        self.assertEqual(200, status, body)
        self.assertFalse(body["AlreadyCreated"])
        self.assertEqual(TRANSFER_ID, body["TransferId"])
        self.assertGreater(body["ExpiresUnixMs"], clipman_server.now_ms())

        status, events = self.events(TARGET)
        self.assertEqual(200, status)
        kinds = [event["Kind"] for event in events["Events"]]
        self.assertEqual(["envelope"], kinds)
        self.assertEqual("envelope", events["Events"][0]["Kind"])
        self.assertEqual(TRANSFER_ID, events["Events"][0]["TransferId"])
        self.assertNotIn("Recipients", events["Events"][0], "Recipients are server bookkeeping only.")

        status, other = self.events(OTHER_TARGET)
        self.assertEqual(200, status)
        self.assertEqual([], other["Events"], "A device that is not a target learns nothing.")

    def test_the_envelope_is_stored_opaque_and_outside_the_database_root(self) -> None:
        status, _ = self.create_transfer()
        self.assertEqual(200, status)
        envelope_path = self.relay_root() / TRANSFER_ID / "relay-envelope.json"
        self.assertTrue(envelope_path.exists())
        stored = json.loads(envelope_path.read_text(encoding="utf-8"))
        self.assertEqual(ENCRYPTED_META, stored["encrypted_meta_b64"])
        self.assertEqual(WRAPPED_CEK, stored["recipients"][0]["wrapped_cek_b64"])
        self.assertNotIn("Demo", envelope_path.read_text(encoding="utf-8"))
        self.assertFalse((self.relay_root().parent / "Databases").exists(),
                         "The relay must never create database buckets.")

    def test_creating_the_same_envelope_twice_is_idempotent(self) -> None:
        first_status, first = self.create_transfer()
        second_status, second = self.create_transfer()
        self.assertEqual(200, first_status)
        self.assertEqual(200, second_status)
        self.assertTrue(second["AlreadyCreated"])
        self.assertEqual(first["Cursor"], second["Cursor"])
        status, events = self.events(TARGET)
        self.assertEqual(1, len(events["Events"]), "A retried envelope must not be delivered twice.")

    def test_a_transfer_id_cannot_be_claimed_by_another_sender(self) -> None:
        self.assertEqual(200, self.create_transfer()[0])
        status, body = self.create_transfer(sender=STRANGER)
        self.assertEqual(409, status)
        self.assertEqual("transfer_id already belongs to another sender", body["Error"])

    def test_envelope_validation_rejects_foreign_and_incomplete_input(self) -> None:
        missing_recipient = self.envelope()
        missing_recipient["recipients"] = []
        status, body = self.post_json("/api/v2/relay/envelopes", missing_recipient)
        self.assertEqual(400, status)

        wrong_target = self.envelope()
        wrong_target["recipients"][0]["device_id"] = OTHER_TARGET
        status, _ = self.post_json("/api/v2/relay/envelopes", wrong_target)
        self.assertEqual(400, status)

        bad_mode = self.envelope()
        bad_mode["mode"] = "always"
        status, _ = self.post_json("/api/v2/relay/envelopes", bad_mode)
        self.assertEqual(400, status)

        too_big = self.envelope(total_bytes=2 * 1024 * 1024)
        status, _ = self.post_json("/api/v2/relay/envelopes", too_big)
        self.assertEqual(400, status)

        bad_id = self.envelope()
        bad_id["transfer_id"] = "0123456789ABCDEF0123456789ABCDEF"
        status, _ = self.post_json("/api/v2/relay/envelopes", bad_id)
        self.assertEqual(400, status)

        plaintext_kind = self.envelope()
        plaintext_kind["recipients"][0]["wrapped_cek_b64"] = "not base64!!"
        status, _ = self.post_json("/api/v2/relay/envelopes", plaintext_kind)
        self.assertEqual(400, status)

    def test_long_poll_returns_as_soon_as_an_envelope_arrives(self) -> None:
        results: List[Tuple[int, Any]] = []

        def wait_for_it() -> None:
            results.append(self.events(TARGET, since=0, wait=2))

        waiter = Thread(target=wait_for_it, daemon=True)
        started = time.monotonic()
        waiter.start()
        time.sleep(0.4)
        self.assertEqual(200, self.create_transfer()[0])
        waiter.join(timeout=10)
        elapsed = time.monotonic() - started
        self.assertEqual(1, len(results))
        self.assertEqual("envelope", results[0][1]["Events"][0]["Kind"])
        self.assertLess(elapsed, 2.0, "The long poll must deliver the event before its wait expires.")


class RelayChunkTests(RelayTestBase):
    def setUp(self) -> None:
        super().setUp()
        self.assertEqual(200, self.create_transfer()[0])

    def test_chunks_travel_only_between_the_two_devices(self) -> None:
        data = b"encrypted chunk payload"
        status, body = self.put_chunk(TRANSFER_ID, 0, 0, data)
        self.assertEqual(200, status, body)
        self.assertFalse(body["Unchanged"])
        self.assertEqual(len(data), body["Length"])

        status, payload, headers = self.request(
            "GET", f"/api/v2/relay/transfers/{TRANSFER_ID}/chunks/0/0?device_id={TARGET}")
        self.assertEqual(200, status)
        self.assertEqual(data, payload)
        self.assertEqual("0/0", headers["X-Paxclip-Relay-Chunk"])

        status, _ = self.get_json(
            f"/api/v2/relay/transfers/{TRANSFER_ID}/chunks/0/0?device_id={STRANGER}")
        self.assertEqual(403, status)

        status, _ = self.put_chunk(TRANSFER_ID, 0, 1, b"x", device=STRANGER)
        self.assertEqual(403, status)

    def test_an_identical_chunk_upload_is_accepted_as_unchanged(self) -> None:
        data = b"same bytes"
        self.assertEqual(200, self.put_chunk(TRANSFER_ID, 1, 2, data)[0])
        status, body = self.put_chunk(TRANSFER_ID, 1, 2, data)
        self.assertEqual(200, status)
        self.assertTrue(body["Unchanged"])

    def test_different_bytes_for_the_same_chunk_replace_it(self) -> None:
        self.assertEqual(200, self.put_chunk(TRANSFER_ID, 0, 3, b"first try")[0])
        status, body = self.put_chunk(TRANSFER_ID, 0, 3, b"second try")
        self.assertEqual(200, status)
        self.assertFalse(body["Unchanged"])
        _status, payload, _ = self.request(
            "GET", f"/api/v2/relay/transfers/{TRANSFER_ID}/chunks/0/3?device_id={TARGET}")
        self.assertEqual(b"second try", payload)

    def test_a_chunk_larger_than_the_limit_is_refused(self) -> None:
        status, _ = self.put_chunk(TRANSFER_ID, 0, 0, b"x" * 5000)
        self.assertEqual(413, status)

    def test_a_request_for_an_unknown_chunk_is_a_404(self) -> None:
        status, _ = self.get_json(
            f"/api/v2/relay/transfers/{TRANSFER_ID}/chunks/9/9?device_id={TARGET}")
        self.assertEqual(404, status)


class RelayQuotaTests(RelayTestBase):
    def setUp(self) -> None:
        super().setUp()
        self.settings["RelayMaxTotalBytes"] = 11000
        self.settings["RelayMaxChunkBytes"] = 4096

    def test_the_quota_stops_new_blocks_without_losing_existing_ones(self) -> None:
        self.assertEqual(200, self.create_transfer()[0])
        self.assertEqual(200, self.put_chunk(TRANSFER_ID, 0, 0, b"a" * 3500)[0])
        self.assertEqual(200, self.put_chunk(TRANSFER_ID, 0, 1, b"b" * 3500)[0])
        status, body = self.put_chunk(TRANSFER_ID, 0, 2, b"c" * 3500)
        self.assertEqual(507, status)
        self.assertEqual("The relay quota is full", body["Error"])
        status, payload, _ = self.request(
            "GET", f"/api/v2/relay/transfers/{TRANSFER_ID}/chunks/0/0?device_id={TARGET}")
        self.assertEqual(200, status)
        self.assertEqual(3500, len(payload))

    def test_an_expired_transfer_is_swept_and_frees_its_space(self) -> None:
        self.assertEqual(200, self.create_transfer(ttl_hours=1)[0])
        self.assertEqual(200, self.put_chunk(TRANSFER_ID, 0, 0, b"z" * 3500)[0])
        later = clipman_server.now_ms() + 2 * 3600 * 1000
        stats = clipman_server.relay_sweep_transfers(self.settings, now=later)
        self.assertEqual(1, stats["Expired"])
        self.assertFalse((self.relay_root() / TRANSFER_ID).exists())
        self.assertLess(clipman_server.relay_usage_bytes(self.settings), 4096)

    def test_the_quota_evicts_the_transfer_that_expires_first(self) -> None:
        self.settings["RelayMaxTotalBytes"] = 100000
        self.assertEqual(200, self.create_transfer(transfer_id=TRANSFER_ID, ttl_hours=48)[0])
        self.assertEqual(200, self.create_transfer(transfer_id=SECOND_TRANSFER_ID, ttl_hours=1)[0])
        self.assertEqual(200, self.put_chunk(TRANSFER_ID, 0, 0, b"k" * 3500)[0])
        self.assertEqual(200, self.put_chunk(SECOND_TRANSFER_ID, 0, 0, b"j" * 3500)[0])
        self.settings["RelayMaxTotalBytes"] = 6000
        stats = clipman_server.relay_sweep_transfers(self.settings)
        self.assertEqual(1, stats["Evicted"])
        self.assertFalse((self.relay_root() / SECOND_TRANSFER_ID).exists(),
                         "The transfer with the earlier expiry goes first.")
        self.assertTrue((self.relay_root() / TRANSFER_ID).exists())


class RelayAcknowledgementTests(RelayTestBase):
    def setUp(self) -> None:
        super().setUp()
        self.assertEqual(200, self.create_transfer(targets=[TARGET, OTHER_TARGET])[0])

    def test_a_pull_request_reaches_the_sender(self) -> None:
        status, body = self.post_json(f"/api/v2/relay/transfers/{TRANSFER_ID}/pull", {"device_id": TARGET})
        self.assertEqual(200, status)
        self.assertTrue(body["Queued"])
        status, events = self.events(SENDER, since=0)
        kinds = [event["Kind"] for event in events["Events"]]
        self.assertIn("pull_requested", kinds)
        pull = next(event for event in events["Events"] if event["Kind"] == "pull_requested")
        self.assertEqual(TARGET, pull["DeviceId"])

        status, _ = self.post_json(f"/api/v2/relay/transfers/{TRANSFER_ID}/pull", {"device_id": STRANGER})
        self.assertEqual(403, status)

    def test_acknowledging_from_every_target_clears_the_relay_immediately(self) -> None:
        self.assertEqual(200, self.put_chunk(TRANSFER_ID, 0, 0, b"block")[0])
        status, body = self.post_json(f"/api/v2/relay/transfers/{TRANSFER_ID}/ack",
                                      {"device_id": TARGET, "status": "completed"})
        self.assertEqual(200, status)
        self.assertFalse(body["Cleared"], "One target is still pending.")
        status, body = self.post_json(f"/api/v2/relay/transfers/{TRANSFER_ID}/ack",
                                      {"device_id": OTHER_TARGET, "status": "declined"})
        self.assertEqual(200, status)
        self.assertTrue(body["Cleared"])
        self.assertFalse((self.relay_root() / TRANSFER_ID).exists())
        status, events = self.events(SENDER, since=0)
        kinds = [event["Kind"] for event in events["Events"]]
        self.assertEqual("cleared", kinds[-1])

    def test_a_cancelling_acknowledgement_clears_everything(self) -> None:
        status, body = self.post_json(f"/api/v2/relay/transfers/{TRANSFER_ID}/ack",
                                      {"device_id": TARGET, "status": "cancelled"})
        self.assertEqual(200, status)
        self.assertTrue(body["Cleared"])
        self.assertFalse((self.relay_root() / TRANSFER_ID).exists())

    def test_an_invalid_acknowledgement_status_is_refused(self) -> None:
        status, _ = self.post_json(f"/api/v2/relay/transfers/{TRANSFER_ID}/ack",
                                   {"device_id": TARGET, "status": "maybe"})
        self.assertEqual(400, status)

    def test_the_sender_can_cancel_and_only_the_sender(self) -> None:
        status, _payload, _headers = self.request("DELETE", f"/api/v2/relay/transfers/{TRANSFER_ID}",
                                                  headers={"X-Paxclip-Device": TARGET})
        self.assertEqual(403, status)
        status, body, _ = self.request("DELETE", f"/api/v2/relay/transfers/{TRANSFER_ID}",
                                       headers={"X-Paxclip-Device": SENDER})
        self.assertEqual(200, status)
        self.assertTrue(json.loads(body.decode("utf-8"))["Cleared"])
        self.assertFalse((self.relay_root() / TRANSFER_ID).exists())

    def test_a_portrait_of_the_transfer_is_available_to_participants(self) -> None:
        status, body = self.get_json(
            f"/api/v2/relay/transfers/{TRANSFER_ID}?device_id={TARGET}")
        self.assertEqual(200, status)
        self.assertEqual(SENDER, body["SenderDeviceId"])
        self.assertEqual("on_demand", body["Mode"])
        self.assertEqual([TARGET, OTHER_TARGET], body["TargetDeviceIds"])
        self.assertEqual(ENCRYPTED_META, body["Envelope"]["encrypted_meta_b64"])


class RelayPairingTests(RelayTestBase):
    def owner_payload(self) -> Dict[str, Any]:
        return {"device_id": SENDER, "device_name": "DESKTOP", "cert_pin": PIN,
                "public_key_b64": EPHEMERAL_PUB, "ttl_minutes": 10}

    def test_a_pairing_token_is_claimed_once_and_reports_both_sides(self) -> None:
        status, created = self.post_json("/api/v2/relay/pairing", self.owner_payload())
        self.assertEqual(200, status, created)
        token = created["PairToken"]
        self.assertFalse(created["Claimed"])
        self.assertEqual(SENDER, created["Owner"]["device_id"])

        status, claimed = self.post_json(f"/api/v2/relay/pairing/{token}",
                                         {"device_id": TARGET, "device_name": "PHONE",
                                          "cert_pin": "f" * 64, "public_key_b64": EPHEMERAL_PUB,
                                          "proof": "hmac-proof"})
        self.assertEqual(200, status, claimed)
        self.assertTrue(claimed["Claimed"])
        self.assertEqual(TARGET, claimed["Claim"]["device_id"])

        status, read_back = self.get_json(f"/api/v2/relay/pairing/{token}")
        self.assertEqual(200, status)
        self.assertEqual("hmac-proof", read_back["Claim"]["proof"])

        status, _ = self.post_json(f"/api/v2/relay/pairing/{token}",
                                   {"device_id": STRANGER, "device_name": "OTHER",
                                    "cert_pin": "0" * 64, "public_key_b64": EPHEMERAL_PUB,
                                    "proof": "other"})
        self.assertEqual(409, status)

    def test_an_unknown_pairing_token_is_a_404(self) -> None:
        status, _ = self.get_json("/api/v2/relay/pairing/" + "q" * 40)
        self.assertEqual(404, status)

    def test_a_pairing_token_requires_a_valid_device_identity(self) -> None:
        payload = self.owner_payload()
        payload["cert_pin"] = "not-a-pin"
        status, _ = self.post_json("/api/v2/relay/pairing", payload)
        self.assertEqual(400, status)


if __name__ == "__main__":
    unittest.main()