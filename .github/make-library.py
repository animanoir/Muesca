"""Writes a large library: make-library.py folder count. Many names for a few real files, half of them compressed."""
import math, os, random, struct, subprocess, sys, wave

out, count = sys.argv[1], int(sys.argv[2])
RATE = 44100
random.seed(2)
os.makedirs(out + "/source")
files = []
for i in range(24):
    seconds = random.choice([0.2, 0.5, 1, 2, 6, 30])
    f, decay = random.uniform(50, 900), random.uniform(1, 9) / seconds
    path = f"{out}/source/s{i}.wav"
    with wave.open(path, "wb") as w:
        w.setnchannels(2); w.setsampwidth(2); w.setframerate(RATE)
        w.writeframes(b"".join(struct.pack("<hh", *[int(30000 * math.exp(-decay * t / RATE) * math.sin(2 * math.pi * f * t / RATE))] * 2) for t in range(int(seconds * RATE))))
    if i % 2:
        subprocess.run(["afconvert", "-f", "m4af", "-d", "aac", path, path[:-3] + "m4a"], check=True)
        path = path[:-3] + "m4a"
    os.utime(path, (1.7e9 + i, 1.7e9 + i))
    files.append(path)
for i in range(count):
    folder = f"{out}/Pack {i // 250:03}/{('Kicks', 'Hats', 'Drones')[i % 3]}"
    os.makedirs(folder, exist_ok=True)
    source = files[i % len(files)]
    os.link(source, f"{folder}/sample {i:05}{'+metal' if i % 7 == 0 else ''}{os.path.splitext(source)[1]}")
