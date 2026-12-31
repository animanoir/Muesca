"""Writes a few synthetic recordings, to open the app with something in it."""
import math, os, random, struct, sys, wave

out = sys.argv[1]
os.makedirs(out + "/pasos", exist_ok=True)
RATE = 48000
SOUNDS = {
    "azotea_lluvia+field+rain.wav": (90, lambda t, r: 0.25 * r * (0.7 + 0.3 * math.sin(t))),
    "balero_seco+mechanical+dry.wav": (4.8, lambda t, r: (0.9 if t % 0.4 < 0.03 else 0.02) * r),
    "lamina_golpe+hits+metal.wav": (0.9, lambda t, r: math.exp(-t * 7) * math.sin(2 * math.pi * 220 * t)),
    "refri_zumbido+drones.wav": (24, lambda t, r: 0.3 * math.sin(2 * math.pi * 60 * t)),
    "bajo_cuerda_mi+bass.wav": (7.1, lambda t, r: 0.9 * (t / 7.1) ** 1.6 * math.sin(2 * math.pi * 41.2 * t)),
    "pasos/escalera_pasos+field+steps.wav": (16.2, lambda t, r: math.exp(-(t % 0.62) * 18) * r),
    "sin_etiqueta.wav": (2.5, lambda t, r: 0.6 * math.sin(2 * math.pi * 110 * t * (1 + t))),
}
random.seed(1)
for name, (seconds, f) in SOUNDS.items():
    with wave.open(os.path.join(out, name), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(RATE)
        w.writeframes(b"".join(struct.pack("<h", int(32000 * max(-1, min(1, f(i / RATE, random.uniform(-1, 1)))))) for i in range(int(seconds * RATE))))
open(os.path.join(out, "roto.wav"), "wb").write(b"not audio")

# Four channels, as some field recorders write them
with wave.open(os.path.join(out, "ambisonic+field.wav"), "wb") as w:
    w.setnchannels(4); w.setsampwidth(2); w.setframerate(RATE)
    w.writeframes(b"".join(struct.pack("<h", int(9000 * math.sin(i / 40))) * 4 for i in range(RATE)))
