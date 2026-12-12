# Inkling embedding comparison

Compare the app's Swift Inkling decoder against the same decoder with its embedding normalization executed by Core AI. Both runs use the mobile checkpoint, its memory-mapped int8 embedding table, the same float32 dequantization, 48 decoder visits, top-eight expert routing, layer-18 memory and greedy token selection. Only the normalization of the selected embedding rows moves to Core AI. The hybrid includes copying rows into Core AI and copying its output back to MLX.

The default prompt is the app's Balanced-mode rendering of “hi inking”. Each process runs three fresh conversations of up to 32 generated tokens. Time to first token begins after model loading and ends at the first sampled token, including special or thinking tokens. Decode speed excludes that first token. The first turn includes first-use costs. The summary takes the median of the following two turns. Memory measurements cover the entire process through inference. The physical footprint and resident set are reported separately.

## Prepare the input

Use Apple silicon and Xcode with the iOS 27 and macOS 27 SDKs. Run the following from this directory. The public checkpoint needs about 9.5 GB. Keep the downloaded weights and generated model assets outside the repository.

```sh
work="$HOME/InklingBenchmarkData"
mkdir -p "$work/assets"
uvx --from huggingface_hub hf download \
  shinmegamiboson/Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB \
  --revision 5e4fec653bd6de51ff10bb5e1e11b4bdbe09fb45 --local-dir "$work/checkpoint"
uv venv --python 3.13 "$work/venv"
uv pip install --python "$work/venv/bin/python" coreai-core==1.0.0 coreai-torch==0.4.4 \
  torch==2.13.0 safetensors==0.8.0 tokenizers==0.23.3
"$work/venv/bin/python" prepare.py "$work/checkpoint" "$work/assets"
```

An existing copy of that checkpoint can be used as the `checkpoint` directory. The exporter reads its learned norm weight, epsilon, embedding width and tokenizer, and writes two Core AI models for prefill and single-token decode. To test a different turn, pass `--prompt 'Count from one to thirty in words.' --max-tokens 64` and regenerate the assets for both runs. The exporter accepts up to 64 tokens including the chat template. The benchmark uses the 64-token split configuration even on a phone where the app would use 32.

## Run on a Mac

```sh
xcodebuild -project InklingBenchmark.xcodeproj -scheme InklingBenchmarkMac \
  -configuration Release -destination 'platform=macOS,arch=arm64' \
  -derivedDataPath "$work/build" -disableAutomaticPackageResolution build
runner="$work/build/Build/Products/Release/InklingBenchmarkMac"
"$runner" hybrid "$work" "$work/hybrid.json"
"$runner" mlx "$work" "$work/mlx.json"
"$work/venv/bin/python" compare.py "$work/mlx.json" "$work/hybrid.json"
```

The comparison requires identical prompt, device, OS and output tokens across all six turns. It checks every prompt embedding and every distinct generated input used by the decoder against the native MLX embedding, with a maximum absolute error of 0.0001. The JSON receipts preserve individual timings, generated token IDs and checkpoint fingerprints. Keep other GPU work idle during collection. Order and filesystem warmth affect first-turn timing.

## Run on an iPhone

Build the separate `InklingBenchmarkPhone` app for a supported physical iPhone running iOS 27 or later. Use a development profile for `com.regentslabs.inkling-benchmark` with increased memory limit and extended virtual addressing. It uses Regents Mobile's device-specific cold-expert and MLX cache budgets. Copy only the `checkpoint` and `assets` directories into its Documents folder. That needs another 9.5 GB when Regents Mobile already has its own private copy.

Launch with `--benchmark hybrid` and retrieve `Documents/hybrid.json`. Relaunch in a fresh process with `--benchmark mlx` and retrieve `Documents/mlx.json`. With Xcode and a paired development phone, the commands below use that separate app's container.

```sh
app=com.regentslabs.inkling-benchmark
xcrun devicectl device copy to --device "$device" --domain-type appDataContainer \
  --domain-identifier "$app" --source "$work/checkpoint" --destination Documents/checkpoint
xcrun devicectl device copy to --device "$device" --domain-type appDataContainer \
  --domain-identifier "$app" --source "$work/assets" --destination Documents/assets
xcrun devicectl device process launch --device "$device" --terminate-existing "$app" -- --benchmark hybrid
# After hybrid.json appears, copy it before starting the other mode.
xcrun devicectl device copy from --device "$device" --domain-type appDataContainer \
  --domain-identifier "$app" --source Documents/hybrid.json --destination "$work/phone-hybrid.json"
xcrun devicectl device process launch --device "$device" --terminate-existing "$app" -- --benchmark mlx
xcrun devicectl device copy from --device "$device" --domain-type appDataContainer \
  --domain-identifier "$app" --source Documents/mlx.json --destination "$work/phone-mlx.json"
"$work/venv/bin/python" compare.py "$work/phone-mlx.json" "$work/phone-hybrid.json"
```

Alternatively, select the common parent folder in Files on each launch. A successful run can share its measurements, and a failed command-line run writes a mode-specific error file in Documents. A phone receipt is needed to determine performance on that phone.

## Scope of the comparison

The two warm runs start with empty attention caches and the same loaded model and expert store. In Chat, a follow-up can reuse the previous turn’s attention state if the thread and token prefix match. Chat clears the expert cache after each turn. Measure follow-ups in Chat separately, including an edited earlier turn, a different thread, and a retry after Stop. Compare each answer with a fresh conversation containing the same history. Record first visible text separately from the first sampled token. A run can finish its token budget while still thinking.

For split-checkpoint measurements, count one group per distinct routed expert per layer visit. Repeated visits to the same layer can choose different experts. The store’s read count measures expert fetches and its byte count measures requested expert payload. Neither measures physical storage traffic. Use a device trace for actual I/O. A higher reported hit rate can also reflect more tokens sharing a single fetch within a prompt.

The typed Core AI model loader specializes the exported assets in process. A full Core AI decoder would also need the checkpoint's mixed bit-packed expert and head kernels, dynamic top-eight selection and cold-shard access, loop-specific KV caches and layer-18 flash memory. They remain in the production MLX decoder in both runs. This experiment measures a specific hybrid path and cannot establish the speed, memory or model quality of a future full port.

[Mobile checkpoint](https://huggingface.co/shinmegamiboson/Inkling-2-Mini-LookAtMyQuant-3.9-5.6GB/tree/5e4fec653bd6de51ff10bb5e1e11b4bdbe09fb45) · [Apple Core AI conversion and runtime](https://apple.github.io/coreai-torch/)
