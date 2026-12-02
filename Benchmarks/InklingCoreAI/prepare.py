"""Export the real learned embedding norm and tokenize the app's Balanced-mode prompt."""
import argparse
import hashlib
import json
from pathlib import Path

import torch
from coreai_torch import TorchConverter, get_decomp_table
from safetensors import safe_open
from tokenizers import Tokenizer


class EmbeddingNorm(torch.nn.Module):
    def __init__(self, weight, epsilon):
        super().__init__()
        self.register_buffer("weight", weight)
        self.epsilon = epsilon

    def forward(self, rows):
        inverse_rms = torch.rsqrt((rows * rows).mean(dim=-1, keepdim=True) + self.epsilon)
        return rows * inverse_rms * self.weight


def digest(path):
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("checkpoint", type=Path)
    parser.add_argument("output", type=Path, help="the 'assets' folder alongside 'checkpoint'")
    parser.add_argument("--prompt", default="hi inking")
    parser.add_argument("--max-tokens", type=int, default=32)
    args = parser.parse_args()
    if not 2 <= args.max_tokens <= 256:
        parser.error("--max-tokens must be between 2 and 256")
    checkpoint = args.checkpoint
    hashes = {name: digest(checkpoint / name) for name in
              ("config.json", "split.json", "embed_int8.bin", "steering.safetensors", "tokenizer.json")}
    # A different tokenizer or set of weights makes the recorded workload incomparable.
    if hashes["steering.safetensors"] != "f1f4a72676063a9254a930dc6cfc74cd91df5867090a4729eae37b2ee43f0ff9":
        raise ValueError("Expected the split mobile checkpoint's steering weights")
    config = json.loads((checkpoint / "config.json").read_text())["text_config"]
    with safe_open(checkpoint / "steering.safetensors", framework="pt") as file:
        weight = file.get_tensor("model.embed_tokens.embed_norm.weight").float()
    prompt = ("<|message_system|><|content_text|>Thinking effort level: 0.7<|end_message|>"
              f"<|message_user|><|content_text|>{args.prompt}<|end_message|>")
    tokenizer = Tokenizer.from_file(str(checkpoint / "tokenizer.json"))
    ids = tokenizer.encode(prompt, add_special_tokens=False).ids
    if len(ids) > 64:
        parser.error("Choose a prompt of at most 64 tokens including the chat template.")
    model = EmbeddingNorm(weight, config["rms_norm_eps"]).eval()
    args.output.mkdir(parents=True, exist_ok=True)
    for name, length in (("prefill", len(ids)), ("decode", 1)):
        sample = torch.ones(length, config["hidden_size"])
        program = torch.export.export(model, (sample,)).run_decompositions(get_decomp_table())
        converted = TorchConverter().add_exported_program(
            program, input_names=["rows"], output_names=["normalized"]
        ).to_coreai()
        converted.save_asset(args.output / f"{name}.aimodel")
    fixture = {"prompt": prompt, "tokenIDs": ids, "width": config["hidden_size"], "maxTokens": args.max_tokens, "sha256": hashes}
    (args.output / "fixture.json").write_text(json.dumps(fixture, indent=2) + "\n")


if __name__ == "__main__":
    main()
