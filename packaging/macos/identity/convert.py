#!/usr/bin/env python3
"""Convert Agent Link's pinned identity models to Core ML and check parity (U10p).

Run by packaging/macos/convert-identity-models.sh on an Apple Silicon Mac (CI's macos-15 runner or
the owner's Mac). Inputs are the ONNX files pinned in docs/spikes/agent-link-identity.md; their
SHA-256 is checked before anything else. Outputs, next to this script:

  face.mlpackage, voice.mlpackage   ML programs, fp32 (compiled to .mlmodelc by the shell script)
  voice_mean.json                   the fixed centering mean for voice embeddings (256 values)
  parity.json                       cosine between Core ML and onnxruntime for every parity input
  reference.json                    inputs and expected embeddings the Swift tests check against

The parity check is the go condition from the spike: for 50 fixed inputs per model the cosine
between the Core ML embedding and the onnxruntime embedding must be >= 0.999. The script exits
non-zero when it is not met, so no model that fails it is ever committed.
"""

import argparse
import hashlib
import json
import math
import os
import sys
import tarfile

import numpy as np

FACE_SHA256 = "0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79"
VOICE_SHA256 = "9fea6516d7ad6bf0a76c7689f5a49b65d330fad6dde96c91bb4435ffbfe056a1"
PARITY_MIN = 0.999
PARITY_INPUTS = 50
MEAN_UTTERANCES = 300
SAMPLE_RATE = 16000


def sha256(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def check_pin(path, want):
    got = sha256(path)
    if got != want:
        sys.exit(f"{path}: SHA-256 {got}, expected {want}")


def cosine(a, b):
    a = np.asarray(a, dtype=np.float64).ravel()
    b = np.asarray(b, dtype=np.float64).ravel()
    size = np.linalg.norm(a) * np.linalg.norm(b)
    return float(a @ b / size) if size else 0.0


def fbank(waveform):
    """WeSpeaker's front end: Kaldi fbank, 80 bins, 25 ms / 10 ms, no dither, Hamming window, on
    16-bit-scaled samples, then per-utterance mean normalisation. Returns [T, 80] float32."""
    import torch
    import torchaudio.compliance.kaldi as kaldi

    wav = torch.from_numpy(np.asarray(waveform, dtype=np.float32)).unsqueeze(0) * (1 << 15)
    feats = kaldi.fbank(wav, num_mel_bins=80, frame_length=25, frame_shift=10, dither=0.0,
                        sample_frequency=SAMPLE_RATE, window_type="hamming", use_energy=False)
    feats = feats - feats.mean(dim=0, keepdim=True)
    return feats.numpy().astype(np.float32)


def test_waveform(seconds=2.0, seed=0):
    """A deterministic test signal both Python and Swift can rebuild exactly from its formula:
    three sines and a slow amplitude swell, in float32."""
    n = int(seconds * SAMPLE_RATE)
    t = np.arange(n, dtype=np.float64) / SAMPLE_RATE
    f = [220.0 + 40.0 * seed, 470.0 + 15.0 * seed, 1330.0]
    x = 0.30 * np.sin(2 * math.pi * f[0] * t) + 0.20 * np.sin(2 * math.pi * f[1] * t) + 0.05 * np.sin(2 * math.pi * f[2] * t)
    x *= 0.6 + 0.4 * np.sin(2 * math.pi * 0.5 * t)
    return x.astype(np.float32)


def test_face(seed=0):
    """A deterministic 112x112 RGB crop, 0-255, as [1, 3, 112, 112] float32."""
    y, x = np.mgrid[0:112, 0:112].astype(np.float64)
    r = 127.5 + 127.5 * np.sin((x + 3 * seed) / 9.0)
    g = 127.5 + 127.5 * np.cos((y - 2 * seed) / 11.0)
    b = 127.5 + 127.5 * np.sin((x + y + 5 * seed) / 13.0)
    img = np.stack([r, g, b])[None].round().astype(np.float32)
    return img


def to_torch(onnx_path):
    import onnx
    from onnx2torch import convert

    return convert(onnx.load(onnx_path)).eval()


def register_prod():
    """coremltools 9.0 has no converter for aten::prod. onnx2torch turns the
    WeSpeaker graph's ReduceProd (a product of shape entries in a dynamic
    reshape) into torch.prod, so map it onto MIL reduce_prod."""
    from coremltools.converters.mil import Builder as mb
    from coremltools.converters.mil.frontend.torch.ops import _get_inputs
    from coremltools.converters.mil.frontend.torch.torch_op_registry import _TORCH_OPS_REGISTRY, register_torch_op

    if "prod" in _TORCH_OPS_REGISTRY:
        return

    @register_torch_op
    def prod(context, node):
        inputs = _get_inputs(context, node, min_expected=1)
        x = inputs[0]
        kwargs = {}
        # aten::prod(x, dtype) reduces everything; aten::prod(x, dim, keepdim, dtype) one axis.
        if len(inputs) >= 3 and inputs[1] is not None and inputs[1].val is not None:
            kwargs["axes"] = [int(inputs[1].val)]
            kwargs["keep_dims"] = bool(inputs[2].val) if inputs[2] is not None else False
        context.add(mb.reduce_prod(x=x, name=node.name, **kwargs))


def onnx_session(path):
    import onnxruntime as ort

    return ort.InferenceSession(path, providers=["CPUExecutionProvider"])


def convert_face(onnx_path, out_dir):
    import coremltools as ct
    import torch

    sess = onnx_session(onnx_path)
    in_name, out_name = sess.get_inputs()[0].name, sess.get_outputs()[0].name
    out_shape = sess.get_outputs()[0].shape
    model = to_torch(onnx_path)
    example = torch.from_numpy(test_face(0))
    traced = torch.jit.trace(model, example)
    mlmodel = ct.convert(traced, inputs=[ct.TensorType(name="face", shape=(1, 3, 112, 112))], outputs=[ct.TensorType(name="embedding")],
                         convert_to="mlprogram", compute_precision=ct.precision.FLOAT32, minimum_deployment_target=ct.target.macOS13)
    mlmodel.short_description = "SFace 2021dec face embedding (Heron Agent Link). Input: aligned 112x112 RGB crop, raw 0-255."
    path = os.path.join(out_dir, "face.mlpackage")
    mlmodel.save(path)
    rng = np.random.default_rng(1)
    scores = []
    for i in range(PARITY_INPUTS):
        x = test_face(i) if i < 10 else rng.uniform(0, 255, size=(1, 3, 112, 112)).astype(np.float32)
        want = sess.run([out_name], {in_name: x})[0]
        got = mlmodel.predict({"face": x})["embedding"]
        scores.append(cosine(want, got))
    ref = test_face(0)
    return {"onnx_output_shape": out_shape, "embedding_dim": int(np.asarray(sess.run([out_name], {in_name: ref})[0]).size), "cosines": scores,
            "reference": {"input_formula": "test_face(0)", "expected": np.asarray(sess.run([out_name], {in_name: ref})[0]).ravel().tolist()}}


def librispeech_waves(archive, limit):
    """Up to `limit` utterances from a LibriSpeech .tar.gz, one per speaker-chapter first."""
    import soundfile as sf

    waves = []
    with tarfile.open(archive, "r:gz") as tar:
        for member in tar:
            if not member.name.endswith(".flac"):
                continue
            data, rate = sf.read(tar.extractfile(member), dtype="float32")
            if rate != SAMPLE_RATE:
                continue
            waves.append((member.name, data))
            if len(waves) >= limit:
                break
    return waves


def convert_voice(onnx_path, out_dir, speech_archive):
    import coremltools as ct
    import torch

    sess = onnx_session(onnx_path)
    in_name, out_name = sess.get_inputs()[0].name, sess.get_outputs()[0].name
    model = to_torch(onnx_path)
    example = torch.from_numpy(fbank(test_waveform(2.0))[None])
    traced = torch.jit.trace(model, example)
    register_prod()
    shape = ct.Shape(shape=(1, ct.RangeDim(lower_bound=50, upper_bound=3000, default=200), 80))
    mlmodel = ct.convert(traced, inputs=[ct.TensorType(name="feats", shape=shape)], outputs=[ct.TensorType(name="embedding")],
                         convert_to="mlprogram", compute_precision=ct.precision.FLOAT32, minimum_deployment_target=ct.target.macOS13)
    mlmodel.short_description = "WeSpeaker ResNet34 VoxCeleb speaker embedding (Heron Agent Link). Input: [1, T, 80] mean-normalised Kaldi fbank."
    path = os.path.join(out_dir, "voice.mlpackage")
    mlmodel.save(path)

    # The centering mean, from public speech (LibriSpeech dev-clean), never from the owner.
    waves = librispeech_waves(speech_archive, MEAN_UTTERANCES)
    embs = []
    for _, wave in waves:
        feats = fbank(wave)[None]
        embs.append(np.asarray(sess.run([out_name], {in_name: feats})[0]).ravel())
    mean = np.mean(np.stack(embs), axis=0)

    # Parity: 40 real utterances of 1-8 s and 10 synthetic signals.
    scores = []
    for i in range(PARITY_INPUTS):
        if i < 10:
            feats = fbank(test_waveform(1.0 + 0.5 * i, seed=i))[None]
        else:
            wave = waves[(i * 7) % len(waves)][1]
            seconds = 1.0 + (i % 8)
            feats = fbank(wave[: int(seconds * SAMPLE_RATE)])[None]
        want = sess.run([out_name], {in_name: feats})[0]
        got = mlmodel.predict({"feats": feats})["embedding"]
        scores.append(cosine(want, got))
    ref_wave = test_waveform(2.0)
    ref_feats = fbank(ref_wave)
    return {"embedding_dim": int(mean.size), "cosines": scores, "mean": mean.astype(np.float32).tolist(), "mean_from": [n for n, _ in waves][:3] + ["..."],
            "reference": {"input_formula": "test_waveform(2.0)", "fbank": ref_feats.tolist(),
                          "expected": np.asarray(sess.run([out_name], {in_name: ref_feats[None]})[0]).ravel().tolist()}}


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--face", required=True)
    ap.add_argument("--voice", required=True)
    ap.add_argument("--speech", required=True, help="LibriSpeech dev-clean .tar.gz")
    ap.add_argument("--out", required=True)
    ap.add_argument("--reference-out", required=True)
    args = ap.parse_args()
    check_pin(args.face, FACE_SHA256)
    check_pin(args.voice, VOICE_SHA256)

    face = convert_face(args.face, args.out)
    voice = convert_voice(args.voice, args.out, args.speech)

    mean_json = json.dumps({"model": "wespeaker-voxceleb-resnet34", "source": "LibriSpeech dev-clean, first %d utterances" % MEAN_UTTERANCES, "mean": voice["mean"]})
    with open(os.path.join(args.out, "voice_mean.json"), "w") as f:
        f.write(mean_json)
    report = {
        "parity_min": PARITY_MIN,
        "face": {"min_cosine": min(face["cosines"]), "embedding_dim": face["embedding_dim"], "onnx_output_shape": face["onnx_output_shape"], "inputs": len(face["cosines"])},
        "voice": {"min_cosine": min(voice["cosines"]), "embedding_dim": voice["embedding_dim"], "inputs": len(voice["cosines"])},
    }
    with open(os.path.join(args.out, "parity.json"), "w") as f:
        json.dump(report, f, indent=2)
    print(json.dumps(report, indent=2))
    # Every sample on its own: min() can step over a NaN, and an infinite score is no likeness either.
    failed = [name for name, model in (("face", face), ("voice", voice))
              if len(model["cosines"]) != PARITY_INPUTS or not all(PARITY_MIN <= s < math.inf for s in model["cosines"])]
    if failed:
        sys.exit("parity below %.3f for %s" % (PARITY_MIN, ", ".join(failed)))
    if face["embedding_dim"] != 128 or voice["embedding_dim"] != 256:
        sys.exit("unexpected embedding sizes: face %d, voice %d" % (face["embedding_dim"], voice["embedding_dim"]))
    if not np.isfinite(voice["mean"] + face["reference"]["expected"] + voice["reference"]["expected"]).all():
        sys.exit("an embedding has values that are not numbers")
    with open(args.reference_out, "w") as f:
        json.dump({"face": face["reference"], "voice": voice["reference"], "voice_mean_sha256": hashlib.sha256(mean_json.encode()).hexdigest()}, f)


if __name__ == "__main__":
    main()
