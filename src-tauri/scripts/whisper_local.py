#!/usr/bin/env python3
"""Whisper local transcription server. Keeps model in memory, accepts WAV via stdin."""
import sys
import json
import os
import time
from faster_whisper import WhisperModel

def main():
    model_name = os.environ.get("WHISPER_MODEL", "turbo")
    language = os.environ.get("WHISPER_LANGUAGE", "pt")
    device = os.environ.get("WHISPER_DEVICE", "cpu")
    compute = os.environ.get("WHISPER_COMPUTE", "int8")

    sys.stderr.write(f"Loading {model_name} ({device}/{compute})...\n")
    sys.stderr.flush()
    model = WhisperModel(model_name, device=device, compute_type=compute)
    sys.stderr.write("Ready\n")
    sys.stderr.flush()

    # Protocol: read 4-byte LE length, then WAV bytes. Write JSON line response.
    while True:
        header = sys.stdin.buffer.read(4)
        if len(header) < 4:
            break
        length = int.from_bytes(header, "little")
        if length == 0:
            break
        wav_data = sys.stdin.buffer.read(length)
        if len(wav_data) < length:
            break

        tmp = "/tmp/whisper_chunk.wav"
        with open(tmp, "wb") as f:
            f.write(wav_data)

        start = time.time()
        segments, info = model.transcribe(tmp, language=language)
        text = " ".join(s.text for s in segments).strip()
        elapsed = time.time() - start

        result = {"text": text, "elapsed_ms": int(elapsed * 1000)}
        sys.stdout.write(json.dumps(result) + "\n")
        sys.stdout.flush()

if __name__ == "__main__":
    main()
