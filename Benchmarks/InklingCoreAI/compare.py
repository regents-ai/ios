"""Compare two independently recorded Swift benchmark receipts."""
import argparse
import json
import statistics
from pathlib import Path


def summarize(receipt):
    first, *warm = receipt["samples"]
    decode_rates = [sample.get("decodeTokensPerSecond") for sample in warm]
    return {
        "modelLoadSeconds": receipt["modelLoadSeconds"],
        "firstRunFirstTokenSeconds": first["firstTokenSeconds"],
        "warmMedianFirstTokenSeconds": statistics.median(s["firstTokenSeconds"] for s in warm),
        "warmMedianDecodeTokensPerSecond": statistics.median(decode_rates) if None not in decode_rates else None,
        "peakResidentBytes": receipt["peakResidentBytes"],
        "peakPhysicalFootprintBytes": receipt.get("peakPhysicalFootprintBytes"),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("mlx", type=Path)
    parser.add_argument("hybrid", type=Path)
    args = parser.parse_args()
    baseline, candidate = (json.loads(p.read_text()) for p in (args.mlx, args.hybrid))
    if baseline["backend"] != "mlx" or candidate["backend"] != "hybrid":
        raise SystemExit("Supply the MLX result followed by the hybrid result.")
    for key in ("fixture", "hardware", "os"):
        if baseline[key] != candidate[key]:
            raise SystemExit(f"The {key} differs between runs.")
    if len(baseline["samples"]) != 3 or len(candidate["samples"]) != 3:
        raise SystemExit("Each receipt must include the initial turn and two subsequent turns.")
    samples = baseline["samples"] + candidate["samples"]
    if any(sample["tokens"] != samples[0]["tokens"] for sample in samples):
        raise SystemExit("Token predictions differ. Inspect both receipts before comparing performance.")
    error = candidate["maximumEmbeddingError"]
    if not 0 <= error <= 0.0001:
        raise SystemExit(f"Maximum absolute embedding difference {error} exceeds 0.0001.")
    print(json.dumps({
        "hardware": baseline["hardware"], "os": baseline["os"],
        "promptTokens": len(baseline["fixture"]["tokenIDs"]), "generatedTokens": samples[0]["tokens"],
        "maximumAbsoluteEmbeddingError": error, "mlx": summarize(baseline), "hybrid": summarize(candidate),
    }, indent=2))


if __name__ == "__main__":
    main()
