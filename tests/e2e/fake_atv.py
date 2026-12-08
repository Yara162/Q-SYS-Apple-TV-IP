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

AirPlay 2 for Now Playing on a second port, with the same pairing code (and
checks): HTTP pair-setup/pair-verify, HAP framing, RTSP SETUP/RECORD/feedback,
an event channel (which sends one request the client must answer) and the MRP
data stream. It plays the capture's Apple Music track and logs:

    AP PIN START / AP PAIRED / AP VERIFIED / AP RECORD / AP EVENT OK /
    AP DEVICE_INFO <name> / AP CONNECTION_STATE / AP UPDATES / AP FEEDBACK /
    NP COMMAND <n> / NP SEEK <seconds> / NP REPEAT <mode> / NP SHUFFLE <mode>
    / AP DROPPED

Play/pause flips the play state and Next changes the title to "Next Song". If
a file named "drop-airplay" exists when a feedback request arrives, every
AirPlay connection is closed.

Usage: fake_atv.py --port 49999 --mdns-port 49998 --airplay-port 49997
Needs: pip install cryptography "srptools<2" pyatv==0.18.0 dnslib
"""

import argparse
import asyncio
import binascii
import os
import plistlib
import sys
import time

from cryptography.exceptions import InvalidSignature
from cryptography.hazmat.primitives.asymmetric.ed25519 import Ed25519PublicKey
from dnslib import A, DNSRecord, PTR, QTYPE, RR, SRV, TXT
from pyatv.auth.hap_srp import hkdf_expand
from pyatv.auth.hap_tlv8 import TlvValue, read_tlv
from pyatv.auth.server_auth import SERVER_IDENTIFIER
from pyatv.protocols.companion.connection import FrameType
from pyatv.protocols.companion.server_auth import CompanionServerAuth
from pyatv.support import chacha20, opack
from cryptography.hazmat.primitives.asymmetric.x25519 import X25519PublicKey
from pyatv.auth.hap_session import HAPSession
from pyatv.protocols.airplay.channels import BaseDataStreamChannel, DataStreamMessage
from pyatv.protocols.mrp import messages, protobuf as pb
from pyatv.settings import InfoSettings
from pyatv.support.http import parse_request, parse_response

sys.path.insert(0, os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..", "tools"))
from gen_vectors import music_set_state  # noqa: E402  (a Music SET_STATE like the capture's)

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
    store = CLIENT_LTPK  # the paired client, per protocol
    prefix = ""          # event prefix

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
        self.store["key"] = client_pub
        self.store["id"] = client_id
        super()._m5_setup(pairing_data)
        emit(self.prefix + "PAIRED")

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
        if "key" not in self.store or inner[TlvValue.Identifier] != self.store["id"]:
            emit("ERROR pair-verify from an unknown client")
            self.send_to_client(FrameType.PV_Next, {"_pd": b"\x06\x01\x04\x07\x01\x02"})
            return
        try:
            Ed25519PublicKey.from_public_bytes(self.store["key"]).verify(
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


# ---------------------------------------------------------------- AirPlay 2

AIRPLAY_LTPK = {}
AIRPLAY_LINKS = []  # open AirPlay transports, closed together by "drop-airplay"
COCOA_EPOCH = 978307200


def http_message(first_line, headers, body=b""):
    lines = [first_line] + [f"{k}: {v}" for k, v in headers.items()]
    lines.append(f"Content-Length: {len(body)}")
    return ("\r\n".join(lines) + "\r\n\r\n").encode() + body


class HapLink(asyncio.Protocol):
    """An AirPlay TCP link with HAP framing once keys are set."""

    def __init__(self):
        self.transport = None
        self.hap = None
        self.buffer = b""

    def connection_made(self, transport):
        self.transport = transport
        AIRPLAY_LINKS.append(transport)

    def set_keys(self, output_key, input_key):
        self.hap = HAPSession()
        self.hap.enable(output_key, input_key)

    def data_received(self, data):
        self.buffer += self.hap.decrypt(data) if self.hap else data
        try:
            self.handle_buffer()
        except Exception as ex:  # report, keep serving
            emit(f"ERROR AirPlay {type(ex).__name__}: {ex}")

    def write(self, data):
        self.transport.write(self.hap.encrypt(data) if self.hap else data)


def server_keys(shared, salt, client_out_info, client_in_info):
    """(output, input) keys for the receiver: the mirror of the client's
    (pyatv setup_channel's output_info and input_info)."""
    return hkdf_expand(salt, client_in_info, shared), hkdf_expand(salt, client_out_info, shared)


class FakeAirPlay(FakeConnection, HapLink):
    """The AirPlay control link: HTTP pairing, then RTSP under HAP."""
    store = AIRPLAY_LTPK
    prefix = "AP "

    def __init__(self):
        FakeConnection.__init__(self)
        HapLink.__init__(self)
        self.pending_body = None
        self.shared = None

    def connection_made(self, transport):
        HapLink.connection_made(self, transport)

    def data_received(self, data):
        HapLink.data_received(self, data)

    def handle_buffer(self):
        while True:
            request, rest = parse_request(self.buffer)
            if request is None:
                return
            self.buffer = rest
            self.handle_request(request)

    def respond(self, request, code=200, body=b"", content_type=None):
        headers = {"Server": "AirTunes/870.14.1"}
        if "CSeq" in request.headers:
            headers["CSeq"] = request.headers["CSeq"]
        if content_type:
            headers["Content-Type"] = content_type
        proto = f"{request.protocol}/{request.version}"
        self.write(http_message(f"{proto} {code} {'OK' if code == 200 else 'Error'}", headers, body))

    # Pairing replies come back through send_to_client (CompanionServerAuth).
    def send_to_client(self, frame_type, data):
        self.pending_body = data["_pd"]

    def handle_auth(self, request, suffix):
        pairing_data = read_tlv(request.body)
        seqno = int.from_bytes(pairing_data[TlvValue.SeqNo], byteorder="little")
        if suffix == "verify" and seqno == 1:
            self.verify_client_pub = pairing_data[TlvValue.PublicKey]
        self.pending_body = None
        getattr(self, f"_m{seqno}_{suffix}")(pairing_data)
        body = self.pending_body or b""
        self.respond(request, 200, body, "application/octet-stream")
        if self.shared is not None and self.hap is None and suffix == "verify" and seqno == 3:
            self.set_keys(*server_keys(self.shared, "Control-Salt", "Control-Write-Encryption-Key",
                                       "Control-Read-Encryption-Key"))
            emit("AP VERIFIED")

    def enable_encryption(self, output_key, input_key):
        # Called by _m3_verify before the M4 reply is written: keep the shared
        # secret; HAP starts after the reply (handle_auth).
        self.shared = self.keys.verify.exchange(X25519PublicKey.from_public_bytes(self.verify_client_pub))

    def handle_request(self, request):
        path = request.path
        if request.method == "POST" and path == "/pair-pin-start":
            emit("AP PIN START")
            self.respond(request)
        elif request.method == "POST" and path == "/pair-setup":
            self.handle_auth(request, "setup")
        elif request.method == "POST" and path == "/pair-verify":
            self.handle_auth(request, "verify")
        elif request.method == "SETUP":
            body = plistlib.loads(request.body)
            if "streams" in body:
                asyncio.ensure_future(self.setup_data(request, body))
            else:
                if body.get("name") != "The Q-SYS IP Plugin" or body.get("isRemoteControlOnly") is not True:
                    emit(f"ERROR SETUP body {body}")
                asyncio.ensure_future(self.setup_events(request))
        elif request.method == "RECORD":
            emit("AP RECORD")
            self.respond(request)
        elif request.method == "POST" and path == "/feedback":
            if not getattr(self, "feedback_seen", False):
                self.feedback_seen = True
                emit("AP FEEDBACK")
            self.respond(request)
            if os.path.exists("drop-airplay"):
                os.remove("drop-airplay")
                emit("AP DROPPED")
                for t in list(AIRPLAY_LINKS):
                    t.close()
                AIRPLAY_LINKS.clear()
        else:
            emit(f"ERROR AirPlay request {request.method} {path}")
            self.respond(request, 400)

    async def setup_events(self, request):
        keys = server_keys(self.shared, "Events-Salt", "Events-Read-Encryption-Key", "Events-Write-Encryption-Key")
        server = await asyncio.get_running_loop().create_server(lambda: EventSide(keys), "127.0.0.1", 0)
        port = server.sockets[0].getsockname()[1]
        self.respond(request, 200, plistlib.dumps({"eventPort": port}, fmt=plistlib.FMT_BINARY),
                     "application/x-apple-binary-plist")

    async def setup_data(self, request, body):
        stream = body["streams"][0]
        if stream.get("type") != 130 or stream.get("controlType") != 2:
            emit(f"ERROR SETUP streams {stream}")
        keys = server_keys(self.shared, "DataStream-Salt" + str(stream["seed"]),
                           "DataStream-Output-Encryption-Key", "DataStream-Input-Encryption-Key")
        server = await asyncio.get_running_loop().create_server(lambda: DataSide(keys), "127.0.0.1", 0)
        port = server.sockets[0].getsockname()[1]
        reply = {"streams": [{"dataPort": port, "type": 130, "streamID": 1}]}
        self.respond(request, 200, plistlib.dumps(reply, fmt=plistlib.FMT_BINARY), "application/x-apple-binary-plist")


class EventSide(HapLink):
    """Event channel: sends one request; the client must answer 200."""

    def __init__(self, keys):
        super().__init__()
        self.set_keys(*keys)

    def connection_made(self, transport):
        super().connection_made(transport)
        self.write(b"POST /command RTSP/1.0\r\nCSeq: 7\r\nContent-Length: 0\r\n\r\n")

    def handle_buffer(self):
        response, rest = parse_response(self.buffer)
        if response is None:
            return
        self.buffer = rest
        if response.code == 200 and response.headers.get("CSeq") == "7":
            emit("AP EVENT OK")
        else:
            emit(f"ERROR event reply {response.code}")


DS = BaseDataStreamChannel  # pyatv's frame and payload helpers (static methods)


class DataSide(HapLink):
    """Data stream channel: MRP messages in sync frames."""

    def __init__(self, keys):
        HapLink.__init__(self)
        self.set_keys(*keys)
        self.seqno = 0x1_0000_0000
        self.playing = True
        self.title = "Acid Pogo (feat. Sofiloud)"

    def handle_buffer(self):
        while True:
            message, _, self.buffer = DS.decode_message(self.buffer)
            if not message:
                return
            if message.message_type.startswith(b"sync"):
                self.write(DS.encode_message(DataStreamMessage(b"rply" + 8 * b"\x00", 4 * b"\x00",
                                                               message.seqno, 0, b"")))
                payload = DS.decode_payload(message.payload) or {}
                data = payload.get("params", {}).get("data")
                for pb_msg in DS.decode_protobufs(data or b""):
                    self.handle_protobuf(pb_msg)

    def send_protobuf(self, msg):
        self.seqno += 1
        self.write(DS.encode_message(DataStreamMessage(
            b"sync" + 8 * b"\x00", b"comm", self.seqno, 0,
            DS.encode_payload({"params": {"data": DS.encode_protobufs([msg])}}))))

    def send_state(self):
        msg = music_set_state(self.title, 1 if self.playing else 2, 12.0)
        inner = pb.extract_inner(msg)
        inner.playbackQueue.contentItems[0].metadata.elapsedTimeTimestamp = time.time() - COCOA_EPOCH
        self.send_protobuf(msg)

    def handle_protobuf(self, msg):
        inner = pb.extract_inner(msg)
        if msg.type == pb.ProtocolMessage.DEVICE_INFO_MESSAGE:
            emit(f"AP DEVICE_INFO {inner.name}")
            info = InfoSettings()
            info.name = NAME
            reply = messages.device_information(info, SERVER_IDENTIFIER)
            reply.identifier = msg.identifier
            self.send_protobuf(reply)
        elif msg.type == pb.ProtocolMessage.SET_CONNECTION_STATE_MESSAGE:
            emit("AP CONNECTION_STATE")
        elif msg.type == pb.ProtocolMessage.CLIENT_UPDATES_CONFIG_MESSAGE:
            emit("AP UPDATES")
            client = messages.create(pb.ProtocolMessage.SET_NOW_PLAYING_CLIENT_MESSAGE)
            pb.extract_inner(client).client.bundleIdentifier = "com.apple.TVMusic"
            self.send_protobuf(client)
            # As the Apple TV does: name Music's player as the active one.
            player = messages.create(pb.ProtocolMessage.SET_NOW_PLAYING_PLAYER_MESSAGE)
            path = pb.extract_inner(player).playerPath
            path.client.bundleIdentifier = "com.apple.TVMusic"
            path.player.identifier = "Music"
            path.player.displayName = "Music"
            self.send_protobuf(player)
            self.send_state()
        elif msg.type == pb.ProtocolMessage.SEND_COMMAND_MESSAGE:
            cmd = inner.command
            if cmd == pb.CommandInfo_pb2.SeekToPlaybackPosition:
                emit(f"NP SEEK {inner.options.playbackPosition:.1f}")
            elif cmd == pb.CommandInfo_pb2.ChangeRepeatMode:
                emit(f"NP REPEAT {inner.options.repeatMode}")
            elif cmd == pb.CommandInfo_pb2.ChangeShuffleMode:
                emit(f"NP SHUFFLE {inner.options.shuffleMode}")
            else:
                emit(f"NP COMMAND {cmd}")
                if cmd == pb.CommandInfo_pb2.TogglePlayPause:
                    self.playing = not self.playing
                    self.send_state()
                elif cmd == pb.CommandInfo_pb2.NextTrack:
                    self.title = "Next Song"
                    self.send_state()
        else:
            emit(f"AP MESSAGE {pb.ProtocolMessage.Type.Name(msg.type)}")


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
    parser.add_argument("--airplay-port", type=int, default=49997)
    args = parser.parse_args()
    loop = asyncio.get_running_loop()
    server = await loop.create_server(FakeConnection, "127.0.0.1", args.port)
    airplay = await loop.create_server(FakeAirPlay, "127.0.0.1", args.airplay_port)
    await loop.create_datagram_endpoint(lambda: DnsResponder(args.port), local_addr=("127.0.0.1", args.mdns_port))
    emit(f"READY {SERVER_IDENTIFIER}")
    async with server:
        await server.serve_forever()


if __name__ == "__main__":
    try:
        asyncio.run(main())
    except KeyboardInterrupt:
        sys.exit(0)
