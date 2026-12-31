"""Writes a tiny Live Set that uses a sound: make-set.py sound.wav set.als cache.plist

The runner may have no Spotlight, so the Set is also written down in the app's cache, as if it had been found before.
"""
import gzip, os, plistlib, sys

sound, live_set, cache = (os.path.realpath(p) for p in sys.argv[1:4])
with gzip.open(live_set, "wb") as f:
    f.write(f'<Ableton><FileRef><Path Value="{sound}" /></FileRef></Ableton>'.encode())
os.makedirs(os.path.dirname(cache), exist_ok=True)
with open(cache, "wb") as f:
    plistlib.dump({live_set: {"modified": 0.0, "mentions": {"paths": [], "names": []}}}, f)
