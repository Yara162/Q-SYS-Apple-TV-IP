#!/usr/bin/env python3
"""Rebuild the MRP player-state messages of a pyatv debug log as test vectors.

Usage: python gen_mrp_capture.py <atvremote --debug log> [out.lua]

Parses every "<< Receive: Protobuf:" dump that the now-playing model handles,
feeds it to pyatv's own PlayerStateManager and records what pyatv reports after
each message. Fields pyatv's log truncates (archived blobs) are dropped, and the
origin identifier is zeroed. The log itself holds account details: never commit
it; commit only the generated vectors after checking them.
"""
import asyncio
import math
import re
import sys

from google.protobuf import text_format
from pyatv.protocols.mrp import protobuf as pb
from pyatv.protocols.mrp.player_state import PlayerStateManager
from pyatv.protocols.mrp.protobuf import CommandInfo_pb2

PM = pb.ProtocolMessage
KEEP = {PM.SET_STATE_MESSAGE, PM.SET_NOW_PLAYING_CLIENT_MESSAGE, PM.SET_NOW_PLAYING_PLAYER_MESSAGE,
        PM.UPDATE_CLIENT_MESSAGE, PM.SET_DEFAULT_SUPPORTED_COMMANDS_MESSAGE, PM.UPDATE_CONTENT_ITEM_MESSAGE,
        PM.REMOVE_CLIENT_MESSAGE, PM.REMOVE_PLAYER_MESSAGE}


def parse(log):
    blocks = re.findall(r"<< Receive: Protobuf: (type: .*?)\n(?=\d{4}-\d\d-\d\d \d\d:)", log, re.S)
    out = []
    for b in blocks:
        b = "\n".join(l for l in b.split("\n") if not re.match(r'^\s*\w+: ".*\.\.\.$', l))
        m = PM()
        try:
            text_format.Parse(b, m, allow_unknown_extension=True, allow_unknown_field=True)
        except text_format.ParseError:
            continue
        if m.type not in KEEP:
            continue
        scrub(pb.extract_inner(m))
        out.append(m)
    return out


# Only these metadata fields survive; everything else (archived blobs, account
# and library identifiers, artwork) is dropped.
METADATA = ("title", "albumName", "trackArtistName", "duration", "elapsedTime", "genre", "playbackRate",
            "seriesName", "seasonNumber", "episodeNumber", "elapsedTimeTimestamp", "mediaType")
COMMAND_INFO = ("command", "enabled", "active", "repeatMode", "shuffleMode", "skipInterval")
# Titles kept as captured; any other title becomes "Sample Video".
TITLES = {"What It Takes", "Acid Pogo (feat. Sofiloud)", "Fireplace"}


def scrub(inner):
    fields = inner.DESCRIPTOR.fields_by_name
    if "playerPath" in fields and inner.HasField("playerPath"):
        inner.playerPath.origin.ClearField("identifier")
    for name in ("nowPlayingInfo", "request", "playbackQueueCapabilities", "playbackStateTimestamp"):
        if name in fields:
            inner.ClearField(name)
    if "supportedCommands" in fields and inner.HasField("supportedCommands"):
        for info in inner.supportedCommands.supportedCommands:
            kept = {n: getattr(info, n) for n in COMMAND_INFO if info.HasField(n)}
            info.Clear()
            for n, v in kept.items():
                setattr(info, n, v)
    items = []
    if "playbackQueue" in fields and inner.HasField("playbackQueue"):
        q = inner.playbackQueue
        for name in ("context", "requestId", "resolvedPlayerPath", "sendingPlaybackQueueTransaction",
                     "queueIdentifier"):
            q.ClearField(name)
        items = q.contentItems
    elif "contentItems" in fields:
        items = inner.contentItems
    for item in items:
        md = pb.ContentItemMetadata()
        for name in METADATA:
            if item.metadata.HasField(name):
                setattr(md, name, getattr(item.metadata, name))
        if md.HasField("title") and md.title not in TITLES:
            md.title = "Sample Video"
        ident = item.identifier
        item.Clear()
        item.identifier = ident
        if md.ListFields():
            item.metadata.CopyFrom(md)


class FakeProtocol:
    def __init__(self):
        self.handlers = {}

    def listen_to(self, message_type, handler):
        self.handlers[message_type] = handler


def lua_str(s):
    if s is None:
        return "nil"
    return "[==[" + s + "]==]"


def lua_num(v):
    if v is None or (isinstance(v, float) and math.isnan(v)):
        return "nil"
    return repr(float(v)) if isinstance(v, float) else str(v)


def snapshot(psm):
    st = psm.playing
    client = psm.client
    can = {}
    for name, cmd in (("toggle", CommandInfo_pb2.TogglePlayPause), ("next", CommandInfo_pb2.NextTrack),
                      ("previous", CommandInfo_pb2.PreviousTrack), ("seek", CommandInfo_pb2.SeekToPlaybackPosition),
                      ("repeat", CommandInfo_pb2.ChangeRepeatMode), ("shuffle", CommandInfo_pb2.ChangeShuffleMode)):
        info = st.command_info(cmd)
        can[name] = bool(info and info.enabled)
    rep = st.command_info(CommandInfo_pb2.ChangeRepeatMode)
    shu = st.command_info(CommandInfo_pb2.ChangeShuffleMode)
    f = st.metadata_field
    fields = [
        ("app", lua_str(client.display_name if client else None)),
        ("bundle", lua_str(client.bundle_identifier if client else None)),
        ("state", lua_num(st.playback_state)),
        ("title", lua_str(f("title"))), ("artist", lua_str(f("trackArtistName"))),
        ("album", lua_str(f("albumName"))), ("genre", lua_str(f("genre"))),
        ("series", lua_str(f("seriesName"))),
        ("duration", lua_num(f("duration"))), ("elapsed", lua_num(f("elapsedTime"))),
        ("timestamp", lua_num(f("elapsedTimeTimestamp"))), ("rate", lua_num(f("playbackRate"))),
        ("repeat_mode", lua_num(rep.repeatMode if rep and rep.HasField("repeatMode") else None)),
        ("shuffle_mode", lua_num(shu.shuffleMode if shu and shu.HasField("shuffleMode") else None)),
        ("can", "{ " + ", ".join(f'["{k}"] = {str(v).lower()}' for k, v in can.items()) + " }"),
    ]
    return "{ " + ", ".join(f"{k} = {v}" for k, v in fields) + " }"


async def run(messages):
    proto = FakeProtocol()
    psm = PlayerStateManager(proto)
    rows = []
    for m in messages:
        await proto.handlers[m.type](m)
        rows.append((PM.Type.Name(m.type), m.SerializeToString().hex(), snapshot(psm)))
    return rows


def synthetic():
    """Follow-ups the capture lacks: Music becomes the active app, its item is
    updated, its player and then the client go away; Netflix (play state, no
    metadata) becomes active and is removed."""
    def make(kind):
        m = PM()
        m.type = kind
        m.uniqueIdentifier = "00000000-0000-0000-0000-0000000000%02d" % kind
        return m, pb.extract_inner(m)

    out = []
    m, inner = make(PM.SET_NOW_PLAYING_CLIENT_MESSAGE)
    inner.client.bundleIdentifier = "com.apple.TVMusic"
    out.append(m)
    m, inner = make(PM.UPDATE_CONTENT_ITEM_MESSAGE)
    item = inner.contentItems.add()
    item.identifier = "T9SWJRMan::rL5cNctRi"
    item.metadata.elapsedTime = 61.5
    item.metadata.elapsedTimeTimestamp = 818387950.25
    inner.playerPath.client.bundleIdentifier = "com.apple.TVMusic"
    inner.playerPath.player.identifier = "Music"
    out.append(m)
    m, inner = make(PM.REMOVE_PLAYER_MESSAGE)
    inner.playerPath.client.bundleIdentifier = "com.apple.TVMusic"
    inner.playerPath.player.identifier = "Music"
    out.append(m)
    m, inner = make(PM.SET_NOW_PLAYING_CLIENT_MESSAGE)
    inner.client.bundleIdentifier = "com.netflix.Netflix"
    out.append(m)
    m, inner = make(PM.SET_STATE_MESSAGE)
    inner.playbackState = pb.PlaybackState.Playing
    inner.playerPath.client.bundleIdentifier = "com.netflix.Netflix"
    inner.playerPath.player.identifier = "MediaRemote-DefaultPlayer"
    out.append(m)
    m, inner = make(PM.REMOVE_CLIENT_MESSAGE)
    inner.client.bundleIdentifier = "com.netflix.Netflix"
    out.append(m)
    return out


def main():
    log = open(sys.argv[1], encoding="utf-8").read()
    out = sys.argv[2] if len(sys.argv) > 2 else "tests/vectors/mrp_capture.lua"
    rows = asyncio.run(run(parse(log) + synthetic()))
    lines = ["-- Generated by tools/gen_mrp_capture.py from a tvOS 27.2.1 capture. Do not edit by hand.\n",
             "-- MRP player-state messages in arrival order, with pyatv 0.18.0's PlayerStateManager\n",
             "-- result after each one.\n", "return {\n"]
    for name, packed, expect in rows:
        lines.append(f'  {{ name = "{name}", packed = "{packed}",\n    expect = {expect} }},\n')
    lines.append("}\n")
    with open(out, "w", encoding="utf-8") as fh:
        fh.write("".join(lines))
    print(f"wrote {out} ({len(rows)} messages)")


if __name__ == "__main__":
    main()
