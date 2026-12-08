#!/usr/bin/env python3
"""A fake Apple TV for the end-to-end test.

Companion over TCP, built on pyatv 0.18.0's server-side pairing code
(CompanionServerAuth, PIN 1111), plus two checks pyatv itself skips: it
verifies the client's signature in pair-setup M5 and in pair-verify M3.
After pair-verify it answers the session startup requests the way an
Apple TV on tvOS 27.2.1 did in the phase 0 capture, and prints one line per
event to stdout:

    PAIRED / VERIFIED / SESSION / HID <code> <state> / LAUNCH <bundle id> /
    MCC <command> [<argument>] / TEXT <text field contents> / DROPPED / ERROR <text>

A text field counts as focused while a file named "focus-text" exists in the
working directory; _tiStart then returns an RTI archive with its contents.

A small DNS responder on UDP answers _companion-link._tcp.local queries.
If a file named "drop-next" exists in the working directory when a
_sessionStart arrives, the fake replies, deletes the file and closes the
connection (to test reconnecting).

Usage: fake_atv.py --port 49999 --mdns-port 49998
Needs: pip install cryptography "srptools<2" pyatv==0.18.0 dnslib
"""

import argparse
import asyncio
import binascii
import os
import plistlib
import sys

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
from dnslib import A, DNSRecord, PTR, QTYPE, RR, SRV, TXT
from pyatv.auth.hap_srp import hkdf_expand
from pyatv.auth.hap_tlv8 import TlvValue, read_tlv
from pyatv.auth.server_auth import SERVER_IDENTIFIER
from pyatv.protocols.companion.connection import FrameType
from pyatv.protocols.companion.server_auth import CompanionServerAuth
from pyatv.support import chacha20, opack

NAME = "Fake ATV"
SERVICE = "_companion-link._tcp.local"

# The client's long-term public key, learned at pair-setup (kept across
# connections, like a real Apple TV).
CLIENT_LTPK = {}

# The text field's state, shared across connections.
TEXT = {"value": "", "session": bytes(range(16))}


def text_archive():
    """An RTI input archive like the Apple TV's _tiD."""
    return plistlib.dumps({
        "$version": 100000, "$archiver": "RTIKeyedArchiver",
        "$top": {"sessionUUID": plistlib.UID(1), "documentState": plistlib.UID(2)},
        "$objects": ["$null", TEXT["session"], {"docSt": plistlib.UID(3)},
                     {"contextBeforeInput": plistlib.UID(4)}, TEXT["value"]],
    }, fmt=plistlib.PlistFormat.FMT_BINARY)


def apply_text_operation(payload):
    """Apply pyatv-style RTI payloads: clear (textToAssert) or insert text."""
    archive = plistlib.loads(payload)
    objects = archive["$objects"]

    def get(obj, key):
        value = obj.get(key)
        return objects[value.data] if isinstance(value, plistlib.UID) else value

    ops = get(archive["$top"], "textOperations")
    session = get(get(ops, "targetSessionUUID"), "NS.uuidbytes")
    if session != TEXT["session"]:
        emit("ERROR text operation for another session")
        return
    if "textToAssert" in ops:
        TEXT["value"] = ""
    output = get(ops, "keyboardOutput")
    if output and "insertionText" in output:
        TEXT["value"] += get(output, "insertionText")
    emit(f"TEXT {TEXT['value']}")


def emit(line):
    print(line, flush=True)


class FakeConnection(CompanionServerAuth, asyncio.Protocol):
    def __init__(self):
        CompanionServerAuth.__init__(self, NAME)
        self.transport = None
        self.buffer = b""
        self.chacha = None
        self.verify_client_pub = None

    # -- transport -----------------------------------------------------
    def connection_made(self, transport):
        self.transport = transport

    def data_received(self, data):
        self.buffer += data
        while len(self.buffer) >= 4:
            length = int.from_bytes(self.buffer[1:4], "big")
            if len(self.buffer) < 4 + length:
                break
            header, payload = self.buffer[:4], self.buffer[4:4 + length]
            self.buffer = self.buffer[4 + length:]
            try:
                self.frame_received(FrameType(header[0]), header, payload)
            except Exception as ex:  # report, keep serving
                emit(f"ERROR {type(ex).__name__}: {ex}")

    def send_to_client(self, frame_type, data):
        payload = opack.pack(data)
        if self.chacha:
            header = bytes([frame_type.value]) + (len(payload) + 16).to_bytes(3, "big")
            payload = self.chacha.encrypt(payload, aad=header)
        else:
            header = bytes([frame_type.value]) + len(payload).to_bytes(3, "big")
        self.transport.write(header + payload)

    def enable_encryption(self, output_key, input_key):
        self.chacha = chacha20.Chacha20Cipher(output_key, input_key, nonce_length=12)
        emit("VERIFIED")

    # -- frames ----------------------------------------------------------
    def frame_received(self, frame_type, header, payload):
        if frame_type in (FrameType.PS_Start, FrameType.PS_Next, FrameType.PV_Start, FrameType.PV_Next):
            data, _ = opack.unpack(payload)
            self.handle_auth_frame(frame_type, data)
        elif frame_type == FrameType.E_OPACK:
            plain = self.chacha.decrypt(payload, aad=header)
            message, _ = opack.unpack(plain)
            self.handle_message(message)
        else:
            emit(f"ERROR unexpected frame type {frame_type}")

    # Extra check pyatv skips: the client's signature in pair-setup M5.
    def _m5_setup(self, pairing_data):
        key = binascii.unhexlify(self.session.key)
        session_key = hkdf_expand("Pair-Setup-Encrypt-Salt", "Pair-Setup-Encrypt-Info", key)
        inner = read_tlv(chacha20.Chacha20Cipher8byteNonce(session_key, session_key).decrypt(
            pairing_data[TlvValue.EncryptedData], nonce=b"PS-Msg05"))
        controller_x = hkdf_expand("Pair-Setup-Controller-Sign-Salt", "Pair-Setup-Controller-Sign-Info", key)
        client_id, client_pub = inner[TlvValue.Identifier], inner[TlvValue.PublicKey]
        try:
            Ed25519PublicKey.from_public_bytes(client_pub).verify(
                inner[TlvValue.Signature], controller_x + client_id + client_pub)
        except InvalidSignature:
            emit("ERROR pair-setup M5 signature invalid")
            self.transport.close()
            return
        CLIENT_LTPK["key"] = client_pub
        CLIENT_LTPK["id"] = client_id
        super()._m5_setup(pairing_data)
        emit("PAIRED")

    def _m1_verify(self, pairing_data):
        self.verify_client_pub = pairing_data[TlvValue.PublicKey]
        super()._m1_verify(pairing_data)

    # Extra check pyatv skips: the client's signature in pair-verify M3.
    def _m3_verify(self, pairing_data):
        from cryptography.hazmat.primitives import serialization
        from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PublicKey
        shared = self.keys.verify.exchange(X25519PublicKey.from_public_bytes(self.verify_client_pub))
        key = hkdf_expand("Pair-Verify-Encrypt-Salt", "Pair-Verify-Encrypt-Info", shared)
        inner = read_tlv(chacha20.Chacha20Cipher8byteNonce(key, key).decrypt(
            pairing_data[TlvValue.EncryptedData], nonce=b"PV-Msg03"))
        server_pub = self.keys.verify_pub.public_bytes(
            encoding=serialization.Encoding.Raw, format=serialization.PublicFormat.Raw)
        if "key" not in CLIENT_LTPK or inner[TlvValue.Identifier] != CLIENT_LTPK["id"]:
            emit("ERROR pair-verify from an unknown client")
            self.send_to_client(FrameType.PV_Next, {"_pd": b"\x06\x01\x04\x07\x01\x02"})
            return
        try:
            Ed25519PublicKey.from_public_bytes(CLIENT_LTPK["key"]).verify(
                inner[TlvValue.Signature], self.verify_client_pub + inner[TlvValue.Identifier] + server_pub)
        except InvalidSignature:
            emit("ERROR pair-verify M3 signature invalid")
            self.send_to_client(FrameType.PV_Next, {"_pd": b"\x06\x01\x04\x07\x01\x02"})
            return
        super()._m3_verify(pairing_data)

    # -- session -----------------------------------------------------------
    def reply(self, message, content):
        self.send_to_client(FrameType.E_OPACK, {"_x": message["_x"], "_t": 3, "_rT": 0, "_c": content})

    def handle_message(self, message):
        name, msg_type = message.get("_i"), message.get("_t")
        if msg_type == 1:
            if name == "_interest" and "_iMC" in message.get("_c", {}).get("_regEvents", []):
                # Play, Pause, Next, Previous, Volume, SkipForward, SkipBackward
                self.send_to_client(FrameType.E_OPACK, {"_i": "_iMC", "_t": 1, "_x": 1, "_c": {"_mcF": 1807}})
            elif name == "_tiC":
                apply_text_operation(message["_c"]["_tiD"])
            return
        if name == "_systemInfo":
            self.reply(message, {"name": NAME, "model": "AppleTV14,1"})
        elif name == "_touchStart":
            self.reply(message, {"_i": 1})
        elif name == "_sessionStart":
            self.reply(message, {"_sid": 1924543923})
            if os.path.exists("drop-next"):
                os.remove("drop-next")
                emit("DROPPED")
                self.transport.close()
        elif name == "TVRCSessionStart":
            self.reply(message, {"ProtocolVersionKey": "1.2"})
        elif name == "_tiStart":
            if os.path.exists("focus-text"):
                self.reply(message, {"_tiD": text_archive()})
            else:
                self.reply(message, {})
            if not getattr(self, "session_reported", False):
                self.session_reported = True
                emit("SESSION")
        elif name == "_tiStop":
            self.reply(message, {})
        elif name == "FetchLaunchableApplicationsEvent":
            self.reply(message, {
                "tv.twitch": "Twitch",
                "com.plexapp.plex": "Plex",
                "com.apple.TVWatchList": "TV",
                "com.google.ios.youtube": "YouTube",
                "com.apple.TVSettings": "Settings",
            })
        elif name == "_launchApp":
            emit(f"LAUNCH {message['_c']['_bundleID']}")
            self.reply(message, {})
        elif name == "_mcc":
            content = message["_c"]
            arg = content.get("_skpS", content.get("_vol"))
            emit(f"MCC {content['_mcc']}" + (f" {arg}" if arg is not None else ""))
            self.reply(message, {"_vol": 0.5} if content["_mcc"] == 5 else {})
        elif name == "_hidC":
            content = message["_c"]
            emit(f"HID {content['_hidC']} {content['_hBtS']}")
            self.reply(message, {})
        else:
            self.send_to_client(FrameType.E_OPACK, {"_x": message.get("_x"), "_t": 3, "_em": "Unknown", "_ec": 1})


class DnsResponder(asyncio.DatagramProtocol):
    def __init__(self, port):
        self.port = port

    def connection_made(self, transport):
        self.transport = transport

    def datagram_received(self, data, addr):
        query = DNSRecord.parse(data)
        reply = query.reply()
        full = f"{NAME}.{SERVICE}"
        reply.add_answer(RR(SERVICE, QTYPE.PTR, ttl=4500, rdata=PTR(full)))
        reply.add_ar(RR(full, QTYPE.SRV, ttl=120, rdata=SRV(0, 0, self.port, "fake-atv.local")))
        reply.add_ar(RR(full, QTYPE.TXT, ttl=4500, rdata=TXT([b"rpmd=AppleTV14,1"])))
        reply.add_ar(RR("fake-atv.local", QTYPE.A, ttl=120, rdata=A("127.0.0.1")))
        self.transport.sendto(reply.pack(), addr)


async def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=49999)
    parser.add_argument("--mdns-port", type=int, default=49998)
    args = parser.parse_args()
    loop = asyncio.get_running_loop()
    server = await loop.create_server(FakeConnection, "127.0.0.1", args.port)
    await loop.create_datagram_endpoint(lambda: DnsResponder(args.port), local_addr=("127.0.0.1", args.mdns_port))
    emit(f"READY {SERVER_IDENTIFIER}")
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        sys.exit(0)
