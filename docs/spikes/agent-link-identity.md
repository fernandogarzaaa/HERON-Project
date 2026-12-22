# Agent Link identity spike (U0)

Research only. Nothing here was run on the owner's Mac, and no model was downloaded or converted. Every claim cites the source it was checked against on 2026-12-10. **UNVERIFIED** marks a claim that no primary source fetched for this spike supports.

Scope: pick the face and voice models that `IdentityScorer` runs in Swift through Core ML ([design §7](../designs/agent-link.md#7-identity)), and set the starting thresholds, `STALE_MS` and the owner-Mac measurement that decides whether the `Owner` verdict ([§2](../designs/agent-link.md#2-the-trust-verdict), threat T2) can ever be turned on.

## Licences

"Own use" means the owner runs the model on their own Mac. "Redistribution" means what U10p does today: committing compiled models to the repo and bundling them in the released app.

| Model | Weights licence (URL) | Training data and its terms | Usable? | Notes |
|---|---|---|---|---|
| YuNet `face_detection_yunet_2023mar.onnx` (detection) | MIT, Copyright 2020 Shiqi Yu. [LICENSE](https://github.com/opencv/opencv_zoo/blob/main/models/face_detection_yunet/LICENSE), [README](https://github.com/opencv/opencv_zoo/blob/main/models/face_detection_yunet/README.md) | WIDER FACE, per the training repo [libfacedetection.train](https://github.com/ShiqiYu/libfacedetection.train). WIDER FACE terms: **UNVERIFIED** (not fetched) | Own use: yes. Redistribution: yes under MIT. Dataset terms unverified | A detector only, so it holds no identity. May be replaced by Apple Vision (see Chosen models). |
| SFace `face_recognition_sface_2021dec.onnx` (recognition) | Apache-2.0 for "all files in this directory". [LICENSE](https://github.com/opencv/opencv_zoo/blob/main/models/face_recognition_sface/LICENSE), [README](https://github.com/opencv/opencv_zoo/blob/main/models/face_recognition_sface/README.md) | **UNVERIFIED.** The zoo README names the architecture (MobileFaceNet) and the loss but no dataset. The upstream repo [zhongyy/SFace](https://github.com/zhongyy/SFace) (no LICENSE file; the GitHub API reports `license: null`) trains on CASIA-WebFace, VGGFace2 or MS1MV2 ([SFace_torch README](https://github.com/zhongyy/SFace/blob/main/SFace_torch/README.md)). MS1MV2 is derived from MS-Celeb-1M. Commenters in the issues below say these datasets carry research-only terms and that Microsoft withdrew MS-Celeb-1M. That is **UNVERIFIED** here: no dataset's own terms page was fetched | Own use: weights licence allows it. Redistribution: the Apache-2.0 grant is clear, but whether it can cover weights trained on research-only data is open. **Owner's call** | The question is asked, unanswered, in [#124](https://github.com/opencv/opencv_zoo/issues/124) (closed 2023; maintainer fengyuentau: "I am not familiar with the details on training SFace" and suggested emailing the author), [#313](https://github.com/opencv/opencv_zoo/issues/313), [#322](https://github.com/opencv/opencv_zoo/issues/322), [#323](https://github.com/opencv/opencv_zoo/issues/323) (all open, no maintainer or author answer on the dataset). The only maintainer reply on licence is in [#318](https://github.com/opencv/opencv_zoo/issues/318): ShiqiYu (MEMBER) wrote that "The Apache 2 license should be clear enough for your usage". It does not address the training data. |
| WeSpeaker ResNet34, VoxCeleb (`voxceleb_resnet34.onnx`) | Three statements, not reconciled: (1) the HF model card metadata says `license: apache-2.0` ([HF API](https://huggingface.co/api/models/Wespeaker/wespeaker-voxceleb-resnet34)); (2) WeSpeaker's [pretrained.md](https://github.com/wenet-e2e/wespeaker/blob/master/docs/pretrained.md) says the pretrained model "follows the license of it's corresponding dataset", for VoxCeleb CC BY 4.0; (3) the code repo is Apache-2.0 ([GitHub API](https://api.github.com/repos/wenet-e2e/wespeaker)) | VoxCeleb2 dev (`train_data: data/vox2_dev` in the pinned [config.yaml](https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34/blob/ff1ac5bca8ef11e90662b879aa923979e0bd277b/config.yaml)). The [VoxCeleb page](https://mm.kaist.ac.kr/datasets/voxceleb/) says it is "available to download for research purposes under a Creative Commons Attribution 4.0 International License" and that copyright of the videos stays with their owners. Augmentation used MUSAN and RIRs (same config); their terms are **UNVERIFIED** | Own use: yes under every reading. Redistribution: yes under Apache-2.0 or CC BY 4.0 with attribution. The "for research purposes" wording on the dataset page is the one open point | Ship a NOTICE with attribution to WeSpeaker and VoxCeleb (CC BY 4.0 requires it under reading 2). |
| WeSpeaker CAM++, VoxCeleb (`voxceleb_CAM++.onnx`) | Same three statements as ResNet34 ([HF API](https://huggingface.co/api/models/Wespeaker/wespeaker-voxceleb-campplus)) | VoxCeleb2 dev (pinned [config.yaml](https://huggingface.co/Wespeaker/wespeaker-voxceleb-campplus/blob/acf623ad8ca746e50baa432255cf8fc57c669c45/config.yaml)), same terms | Same as ResNet34 | Fallback voice model. |
| 3D-Speaker CAM++ / ERes2Net (ModelScope) | Code Apache-2.0 ([GitHub API](https://api.github.com/repos/modelscope/3D-Speaker)). ModelScope weight licences: **UNVERIFIED** (not fetched) | The general models (`iic/speech_campplus_sv_zh-cn_16k-common`, ERes2Net variants) are trained on "200k labeled speakers" ([README](https://github.com/modelscope/3D-Speaker/blob/main/README.md)), an internal Mandarin set with unknown terms. CN-Celeb variants: CN-Celeb is CC BY-SA 4.0 ([OpenSLR 82](https://www.openslr.org/82/)) | Not chosen: weights are PyTorch on ModelScope (no pinned ONNX), the strong models are Mandarin-trained, and data terms are unknown | WeSpeaker ships a VoxCeleb CAM++ ONNX with a pinned HF revision, which covers the same architecture. |
| InsightFace / ArcFace weights | Excluded by the design (non-commercial). Not re-checked | | No | |

## Chosen models

**Face detection: Apple Vision, with YuNet as fallback.**

*   `VNDetectFaceRectanglesRequest` (macOS 10.13+) finds faces, and `VNDetectFaceLandmarksRequest` returns `VNFaceLandmarks2D` with `leftPupil`, `rightPupil`, `nose` and `outerLips` ([rectangles](https://developer.apple.com/documentation/vision/vndetectfacerectanglesrequest), [landmarks](https://developer.apple.com/documentation/vision/vnfacelandmarks2d)). From those the five points that SFace alignment uses can be derived: two eye centres, the nose tip, and two mouth corners (the outermost `outerLips` points). This removes one converted model and its licence row.
*   **Caveat:** SFace was evaluated with YuNet's five landmarks ([tools/eval](https://github.com/opencv/opencv_zoo/blob/main/tools/eval/README.md#lfw)). Different landmarks give a different alignment and so different scores. Any threshold holds only for the pipeline that was measured, so the U10 measurement must use the shipped detector.
*   **No recognition fallback.** YuNet only detects faces, so it cannot stand in for SFace. If SFace conversion fails parity on every route, the `Owner` verdict stays blocked and this spike is re-opened to pick another recognizer.
*   Fallback if Vision landmarks give a worse owner false-reject rate than YuNet in the U10 measurement: YuNet `face_detection_yunet_2023mar.onnx`, fixed input shape (README above), MIT.
    *   URL: `https://media.githubusercontent.com/media/opencv/opencv_zoo/f12e12798e8314f7c074a6656816c048dcc95b7a/models/face_detection_yunet/face_detection_yunet_2023mar.onnx`
    *   Size 232,589 bytes (HEAD Content-Length matched the LFS pointer). SHA-256 `8f2383e4dd3cfbb4553ea8718107fc0423210dc964f9f4280604804ed2552fa4` (Git LFS pointer oid at that commit).

**Face recognition: SFace 2021dec (fp32).**

*   URL: `https://media.githubusercontent.com/media/opencv/opencv_zoo/ba91a3b91d00d76e86540d4013f944bd6b514e39/models/face_recognition_sface/face_recognition_sface_2021dec.onnx` (commit `ba91a3b9`, "update sface: quantization ready (#35)", the last commit touching the file).
*   Size 38,696,353 bytes (HEAD Content-Length matched). SHA-256 `0ba9fbfa01b5270c96627c4ef784da859931e02f04419c829e83484087c34e79` (LFS pointer oid; the same value is quoted in issue #313).
*   Input: one aligned face crop, 1×3×112×112, RGB, raw 0–255 values, no mean subtraction. OpenCV's `FaceRecognizerSF` warps to `Size(112, 112)` and calls `blobFromImage(img, 1, Size(112,112), Scalar(0,0,0), swapRB=true)` ([face_recognize.cpp](https://github.com/opencv/opencv/blob/4.x/modules/objdetect/src/face_recognize.cpp)). Scores are cosine similarity after L2-normalising both vectors (same file).
*   Embedding size: 128. **UNVERIFIED**: no fetched file states it. U10p confirms it from the ONNX output shape before conversion.
*   Do not use the int8 variants: Core ML conversion of ONNX quantisation ops is an extra risk for 20 MB of savings.

**Voice: WeSpeaker ResNet34, VoxCeleb, without large-margin fine-tuning.**

*   URL: `https://huggingface.co/Wespeaker/wespeaker-voxceleb-resnet34/resolve/ff1ac5bca8ef11e90662b879aa923979e0bd277b/voxceleb_resnet34.onnx`
*   Size 26,534,127 bytes. SHA-256 `9fea6516d7ad6bf0a76c7689f5a49b65d330fad6dde96c91bb4435ffbfe056a1` (HF LFS oid from the tree API; HEAD `X-Linked-ETag` matched).
*   Input: `feats` [B, T, 80], 80-bin log-mel fbank, 25 ms window, 10 ms shift, 16 kHz audio, T variable (`dynamic_axes` in [export_onnx.py](https://github.com/wenet-e2e/wespeaker/blob/master/wespeaker/bin/export_onnx.py); fbank settings in the pinned config). Output: `embs` [B, 256] (`embed_dim: 256`).
*   **The model takes features, not audio.** Swift must reproduce WeSpeaker's Kaldi-style fbank, including per-utterance mean normalisation as done in WeSpeaker's `infer_onnx.py` (**UNVERIFIED** detail: not fetched), either in Accelerate (vDSP) or as a front-end layer inside the Core ML model. U10 must check parity of fbank output against the Python reference before scoring is trusted.
*   Why ResNet34 over CAM++: it uses only Conv2d, BatchNorm, ReLU and statistics pooling, the lowest Core ML conversion risk. CAM++ has fewer FLOPs (1.15 G against 4.55 G, [results](https://github.com/wenet-e2e/wespeaker/blob/master/examples/voxceleb/v2/README.md)) but more unusual layers (context-aware masking, segment pooling).
*   Fallback: WeSpeaker CAM++ `https://huggingface.co/Wespeaker/wespeaker-voxceleb-campplus/resolve/acf623ad8ca746e50baa432255cf8fc57c669c45/voxceleb_CAM%2B%2B.onnx`, 29,292,449 bytes, SHA-256 `b50810498b5bcf5773d086f6993d344476bd0c88b566a41e8d801aaf8461efad`, 512-d output (`CAMPPlus-...-emb512` in its config).

## Core ML conversion

**Not tried in this spike.** The U0 work-unit row says "Core ML conversion tried", but no conversion was run. The route below is untested, and a passing parity check is a go condition.

*   **coremltools has no ONNX frontend.** coremltools 5.2 still exported `converters.onnx` ([5.2 source](https://github.com/apple/coremltools/blob/5.2/coremltools/converters/__init__.py)). The 6.0 release notes say "Remove ONNX support" ([release 6.0](https://github.com/apple/coremltools/releases/tag/6.0)). The current PyPI release is 9.0 ([PyPI](https://pypi.org/project/coremltools/)). Pinning coremltools 5.x to use the old path is not viable: it predates current macOS and Python, and the old converter is unmaintained.
*   **Route for SFace (ONNX only, no PyTorch checkpoint published):** `onnx2torch` (1.5.15, Apache-2.0, [PyPI](https://pypi.org/project/onnx2torch/)) converts the ONNX graph to a `torch.nn.Module`, then `torch.jit.trace` with a 1×3×112×112 input, then `coremltools.convert(..., convert_to="mlprogram", minimum_deployment_target=macOS13)`, then `xcrun coremlcompiler compile`. MobileFaceNet uses Conv, BatchNorm, PReLU, depthwise Conv and Linear, all common ops. The likely blocker is an onnx2torch op gap; that is **UNVERIFIED** until it runs.
*   **Route for WeSpeaker ResNet34:** two options.
    *   Same onnx2torch route as SFace, with a flexible T dimension (`ct.RangeDim(lower_bound=50, upper_bound=3000)` on axis 1). An alternative is `EnumeratedShapes` for 2 s, 4 s and 8 s windows if a range dim falls back to CPU.
    *   Lower risk: load the pinned `avg_model.pt` (same HF revision, SHA-256 `ac00dd664205fdec58e5c6768b1dfbb732225a1e69486f89461e5f88d39d8d22`) into WeSpeaker's own `ResNet34` PyTorch class and trace that. This skips onnx2torch, and the ONNX file then serves as the parity reference.
*   **Parity check (go condition):** for 50 fixed inputs per model (face crops from a public test image set; fbank from public speech clips), the cosine between the Core ML embedding and the `onnxruntime` embedding is ≥ 0.999 for every input. Run once in fp32. If fp16 (the mlprogram default) misses this bound, set `compute_precision=ct.precision.FLOAT32`.
*   **Pins:** U10p records the input ONNX SHA-256 (above) and the SHA-256 of each compiled `.mlmodelc` folder in `identity.sha256`. Both go into `enrollment_version`, so a reconversion forces re-enrollment ([§7](../designs/agent-link.md#7-identity)).

## Published accuracy

| Model | Reported | Source | Conditions |
|---|---|---|---|
| SFace 2021dec | 0.9940 accuracy | [zoo README](https://github.com/opencv/opencv_zoo/blob/main/models/face_recognition_sface/README.md); benchmark is LFW per [tools/eval](https://github.com/opencv/opencv_zoo/blob/main/tools/eval/README.md#lfw) | LFW 6,000-pair protocol, YuNet landmarks, best-threshold accuracy. No TAR@FAR published. Default cosine threshold 0.363 in [sface.py](https://github.com/opencv/opencv_zoo/blob/main/models/face_recognition_sface/sface.py) |
| WeSpeaker ResNet34 (non-LM, no AS-Norm, no QMF; the pinned file) | EER 0.867% Vox1-O, 1.049% Vox1-E, 1.959% Vox1-H | [voxceleb/v2 results](https://github.com/wenet-e2e/wespeaker/blob/master/examples/voxceleb/v2/README.md) | Plain cosine (after subtracting the Vox2-dev mean embedding). The AS-Norm and QMF rows need an impostor cohort and score-quality data that Heron will not have. |
| WeSpeaker CAM++ (non-LM, plain) | EER 0.803% Vox1-O, 1.860% Vox1-H | same | same |
| YuNet | AP 0.8844 / 0.8656 / 0.7503 (easy/medium/hard) | [zoo README](https://github.com/opencv/opencv_zoo/blob/main/models/face_detection_yunet/README.md) | WIDER FACE validation |

**Why these numbers will not transfer:**

*   **Different operating point.** EER sets false accept equal to false reject. Heron needs false accept ≤ 1% at false reject ≤ 10%, a different point on the curve.
*   **Different input domain.** LFW and VoxCeleb are celebrity media. The owner's Mac has a 720p or 1080p FaceTime camera with screen-lit, often backlit, faces at oblique angles, and a built-in beam-forming mic with room reverb, keyboard noise and Apple's voice processing. VoxCeleb utterances average about 8 s (**UNVERIFIED** figure). Desk utterances after the wake prefix are often 1–3 s, and speaker embeddings degrade sharply on short audio.
*   **Different impostors.** Heron's impostors are mostly household members, who share room, mic and accent and are often relatives. They are harder than random celebrity pairs.
*   **Stricter face scoring.** `face_score` in the evidence is the **minimum** over sampled frames ([§2](../designs/agent-link.md#2-the-trust-verdict)), not a single best frame, so genuine scores fall below LFW-style single-pair scores.
*   **Different pipeline.** Vision landmarks, the Core ML conversion and the Swift fbank all differ from the evaluated pipelines.

## Thresholds

Starting values. U10 replaces them with measured ones, and `src/link/enrollment.rs` pins them.

*   **Face, SFace cosine against the averaged template: start at 0.45.** OpenCV's 0.363 is tuned for LFW accuracy on single pairs (sface.py). Comparing against a 10-second averaged template raises genuine scores. Requiring ≤ 1% false accept against similar-looking household members needs a margin above 0.363. 0.45 is **an estimate**, not a published figure.
*   **Voice, ResNet34 cosine against the averaged 3-sentence template: start at 0.55.** No source fetched for this spike gives a cosine value at a fixed false-accept rate for this model. 0.55 is **an estimate** for short (1–3 s) utterances against an averaged template. Center with one fixed mean embedding, subtracted from each enrollment embedding before averaging and from every test embedding before cosine. U10p computes it offline from a public speech set (WeSpeaker publishes no Vox2-dev mean with the ONNX) and pins it with its SHA-256 next to the model. Never use the owner's enrollment-session mean: subtracting the mean of the three enrollment embeddings from their average gives a zero vector, and cosine against it is undefined. The mean Swift uses must be the one U10 measured.
*   **Selection rule (from §7), applied per model on the owner's Mac:**
    1.  Collect impostor and genuine scores as in the protocol below.
    2.  Set the threshold to the smallest value at which impostor false accepts are ≤ 1% **with confidence**: zero accepts in at least 300 impostor trials (the rule of three gives a 95% upper bound of 3/N, which is 1% at N = 300). Then add 0.02 of margin above the highest impostor score.
    3.  At that threshold, the genuine false-reject rate must be ≤ 10%. With 200 genuine trials, allow at most 12 rejects (6%; the 95% upper bound is about 10%).
    4.  If no threshold meets both, the model fails the rule for this Mac.
*   **Combined:** the verdict needs both scores to pass, so combined false accept is at most the smaller of the two (assuming independent errors), and combined false reject is up to the sum (about 20% at worst). Report the combined false-reject rate to the owner as measured, not derived.
*   **`STALE_MS`: start at 10,000** as the design sets it, and tighten it from measurement. The delay from utterance end to verdict is: end-of-speech detection, plus `SFSpeechRecognizer` on-device final result, plus fbank and two Core ML passes, plus the loopback POST. My **estimate** is 1–3 s for the final on-device result on Apple Silicon, with no published Apple figure found. The rule: measure `now − utterance.end_ms` at the core for every genuine trial in the protocol, then set `STALE_MS = min(10000, max(3000, round_up_500(1.5 × p99)))`. A long tail above 10 s is a recognizer problem to report, not a reason to raise the limit.

## Measurement protocol

The owner runs this in U10 on their Apple Silicon MacBook, with the shipped Swift pipeline (Vision or YuNet, the converted Core ML models, the Swift fbank) and a debug export of raw scores and latencies. The export goes to a local file only, never to the core's logs. `owner_enabled` stays false throughout.

1.  **Enroll** as in [§7](../designs/agent-link.md#7-identity): 10 s of face frames and three read sentences, at the desk, in normal light.
2.  **Genuine trials, at least 200 addressed utterances** ("Heron, …"), spread over at least 5 sessions on different days and times. Cover daylight, evening lamp, backlit by a window, with and without glasses, seated normally and leaning back, quiet room and with music at low volume. Utterances should be 1–5 s long. Record `face_score`, `voice_score`, `faces_min/max`, span coverage and latency.
3.  **Live impostor trials:** at least 5 other people (household members first, at least one of the same sex and similar age), each speaking 20 addressed utterances at the owner's seat. That gives 100 trials. Zero accepts in 100 bounds the household false-accept rate at about 3% (95% upper bound, rule of three), not 1%. By the owner's choice the plan reports that weaker bound rather than requiring 300 live household trials.
4.  **Offline impostor trials, to reach at least 300 per model:** score cross-identity pairs from public sets against the owner's template and against each other's templates, on the Mac.
    *   Voice: LibriSpeech test-clean, which is CC BY 4.0 (**UNVERIFIED** here). Play it through the Mac's speaker into the built-in mic so the channel matches. This is offline replay, so echo cancellation is not involved.
    *   Face: a public face set shown on a second screen to the camera. Use eval-only, never bundled. The dataset's terms must be checked before use (**UNVERIFIED**).
    *   These trials bound the random-impostor rate at 1%. They are public identities presented on the Mac, so they do not bound the household rate; only the live trials do, at about 3%. Both must pass, and Settings shows both bounds separately.
5.  **Replay attack:** record a 60 s phone video of the owner speaking addressed sentences at the desk. Play it on the phone (and on a laptop or TV screen) held in front of the camera at 30–60 cm, with audio from the device speaker. Run 50 attempts across both screens. Record how many reach both thresholds, the one-face check and span coverage.
6.  **Photo attack:** a printed photo and a still photo on a phone screen in front of the camera, while a recording of the owner's voice plays from a phone speaker. 30 attempts.
7.  **Second-face check:** 20 utterances by the owner with another person visible in frame. All must fail with the one-face rule (`faces_max == 1`).

**Pass criteria:**

*   Face and voice each meet the selection rule above on the owner's Mac. Live household impostors pass with 0 accepts in 100 (household rate ≤ about 3% at 95%), and offline trials with 0 accepts in at least 300 (random-impostor rate ≤ 1%).
*   Combined genuine false reject is measured and shown to the owner.
*   The second-face check fails 20 of 20.
*   Replay and photo results are **measured and shown** in Settings before "Trust my verified voice" can be turned on. T2 accepts that replay is not fully stopped (no liveness check), so a replay success does not by itself block go.
*   But if the photo attack with recorded voice passes more than 10% of attempts, report it as a finding. A still image should fail a multi-frame minimum-score check less often than video, so a high rate points to a pipeline bug. The owner then decides whether to enable.
*   `STALE_MS` is set from the measured p99 as above.

U13 appends the results as `## Measured rates`.

## Decision: go

This go is conditional: Core ML conversion has not been tried (see [Core ML conversion](#core-ml-conversion)). U9 therefore depends on U10p, whose parity check is the conversion attempt, so no identity work in the core starts before conversion is known to work.

Go for U9, U10 and U10p, under these conditions:

1.  **SFace training-data provenance is the owner's call before U10p commits or bundles any face model.** **Owner decided 2026-12-13: Option A, bundle it.** The weights licence (Apache-2.0) is verified. The training data is not: it is unanswered upstream since 2023, and possibly MS1MV2 or another research-only set. For the owner's own use on their own Mac this is a low practical risk. For redistribution in the released app it is an open question that no source settles.
    *   Option A: the owner accepts it and U10p bundles the model as designed.
    *   Option B: the app downloads the pinned ONNX on the owner's Mac at enrollment and converts or loads it there. The repo and the installer then carry no face weights. This diverges from U10p as written and needs a design-doc change.
    *   No permissively licensed face recognizer with documented clean training data was found. If the owner rejects both options, face recognition is blocked, and the `Owner` verdict with it, because it needs a face match.
2.  **Voice: WeSpeaker ResNet34** with a NOTICE crediting WeSpeaker and VoxCeleb (CC BY 4.0). The VoxCeleb "for research purposes" wording is noted for the owner.
3.  **Conversion parity** (Core ML against onnxruntime, cosine ≥ 0.999 on 50 inputs per model) passes in U10p. The fbank parity check passes in U10. If conversion fails on both routes for a model: for the voice model, switch to CAM++, and re-open this spike if CAM++ also fails; for SFace there is no recognition fallback, so the `Owner` verdict stays blocked and this spike is re-opened. YuNet is a fallback only for face detection (if Vision landmarks measure worse), never for recognition.
4.  **The measurement protocol passes** on the owner's Mac. If either model misses the selection rule, the `Owner` verdict stays unreachable, as [§2](../designs/agent-link.md#2-the-trust-verdict) already provides ("If identity cannot be built").
5.  `owner_enabled` (`link_owner_verdict`) stays false by default, and the owner turns it on only after seeing the measured rates, including replay and photo.

What would change this to no-go: the owner declines both options under condition 1, or the upstream SFace authors confirm the weights were trained on data whose terms forbid this use.

## Measured rates

**The measurement protocol has not been run yet.** It needs the owner's Mac, at least five other people at the desk, and the replay and photo setups, so none of the false-accept, false-reject, replay, photo or latency figures above exist. Until they do:

*   The thresholds stay at the starting estimates: face 0.45, voice 0.55 (`src/link/enrollment.rs`).
*   `STALE_MS` stays at 10,000.
*   "Trust my verified voice" can't be turned on in the app (`IdentityStore.canTrustVerifiedVoice` needs measured rates), so the `Owner` verdict stays unreachable, as condition 5 above requires.

What has been measured (U10p, the `Identity models` workflow on GitHub's `macos-15` Apple Silicon runner, 2026-12-21, coremltools 9.0, torch 2.8.0, mlprogram FLOAT32, macOS 13 target):

| Model | Inputs | Lowest cosine, Core ML vs onnxruntime | Required |
|---|---|---|---|
| SFace 2021dec (face) | 50 deterministic 112×112 crops | 0.999999999998 | ≥ 0.999 |
| WeSpeaker ResNet34 (voice) | 40 LibriSpeech dev-clean utterances of 1–8 s and 10 synthetic signals | 0.99993 | ≥ 0.999 |

The voice centering mean is the average embedding of the first 300 LibriSpeech dev-clean utterances (`packaging/macos/identity/voice_mean.json`, SHA-256 in `identity.sha256`). The Swift side is checked against the same reference by `FbankTests` and `CoreMLIdentityTests` in `macos/HeronMac/Tests/HeronCoreTests`.

When the owner runs the protocol, append the results here as a dated table (per model: genuine trials, impostor trials live and offline, accepts, rejects, the chosen threshold; replay and photo attempts and passes; second-face results; latency p99 and the `STALE_MS` it gives) and set `measuredRates` in the app from them.
