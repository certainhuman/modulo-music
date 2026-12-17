"""Plays each file or URL given through the libmpv given, as fast as it
decodes, and says which codec each was and whether it played to its end.
Fails if any did not, or if libmpv does not load.

    python3 check.py /path/libmpv.so.2 song.flac https://example.com/song.mp3
"""
import ctypes
import sys
import time

lib = ctypes.CDLL(sys.argv[1])
P = ctypes.c_void_p
lib.mpv_create.restype = P
lib.mpv_initialize.argtypes = [P]
lib.mpv_set_option_string.argtypes = [P, ctypes.c_char_p, ctypes.c_char_p]
lib.mpv_command.argtypes = [P, ctypes.POINTER(ctypes.c_char_p)]
lib.mpv_get_property_string.argtypes = [P, ctypes.c_char_p]
lib.mpv_get_property_string.restype = P
lib.mpv_free.argtypes = [P]
lib.mpv_request_log_messages.argtypes = [P, ctypes.c_char_p]
lib.mpv_terminate_destroy.argtypes = [P]
lib.mpv_client_api_version.restype = ctypes.c_ulong


class Event(ctypes.Structure):
    _fields_ = [("event_id", ctypes.c_int), ("error", ctypes.c_int),
                ("reply_userdata", ctypes.c_uint64), ("data", P)]


class EndFile(ctypes.Structure):
    _fields_ = [("reason", ctypes.c_int), ("error", ctypes.c_int)]


class LogMessage(ctypes.Structure):
    _fields_ = [("prefix", ctypes.c_char_p), ("level", ctypes.c_char_p),
                ("text", ctypes.c_char_p)]


lib.mpv_wait_event.argtypes = [P, ctypes.c_double]
lib.mpv_wait_event.restype = ctypes.POINTER(Event)
lib.mpv_error_string.argtypes = [ctypes.c_int]
lib.mpv_error_string.restype = ctypes.c_char_p

FILE_LOADED, END_FILE, LOG = 8, 7, 2
REASONS = {0: "end", 2: "stopped", 3: "quit", 4: "error", 5: "redirect"}

version = lib.mpv_client_api_version()
print(f"libmpv client API {version >> 16}.{version & 0xFFFF}")

failed = 0
for item in sys.argv[2:]:
    mpv = lib.mpv_create()
    for key, value in [("ao", "null"), ("ao-null-untimed", "yes"),
                       ("vid", "no"), ("audio-display", "no"),
                       ("network-timeout", "20")]:
        lib.mpv_set_option_string(mpv, key.encode(), value.encode())
    lib.mpv_initialize(mpv)
    lib.mpv_request_log_messages(mpv, b"warn")
    args = (ctypes.c_char_p * 3)(b"loadfile", item.encode(), None)
    lib.mpv_command(mpv, args)
    codec, reason, notes = None, None, []
    deadline = time.time() + 60
    while reason is None and time.time() < deadline:
        event = lib.mpv_wait_event(mpv, 1.0).contents
        if event.event_id == FILE_LOADED:
            value = lib.mpv_get_property_string(mpv, b"audio-codec-name")
            if value:
                codec = ctypes.cast(value, ctypes.c_char_p).value.decode()
                lib.mpv_free(value)
        elif event.event_id == END_FILE:
            end = ctypes.cast(event.data, ctypes.POINTER(EndFile)).contents
            reason = REASONS.get(end.reason, str(end.reason))
            if end.reason == 4:
                notes.append(lib.mpv_error_string(end.error).decode())
        elif event.event_id == LOG:
            message = ctypes.cast(event.data, ctypes.POINTER(LogMessage)).contents
            notes.append(message.text.decode().strip())
    lib.mpv_terminate_destroy(mpv)
    ok = reason == "end" and codec is not None
    failed += not ok
    name = item.rsplit("/", 1)[-1]
    detail = "; ".join(notes)
    print(f"{'ok  ' if ok else 'FAIL'} {name:<16} {codec or '-':<10} {reason or 'timed out'}"
          + (f"  ({detail})" if detail and not ok else ""))

sys.exit(1 if failed else 0)
