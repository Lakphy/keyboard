"""Rebuild six products and retrain the distillation layer in a temporary tree."""
import filecmp
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

ROOT = Path(__file__).resolve().parents[2]
FILES = ROOT / "OfflineData/files/build"
LANG = ROOT / "Tools/Language"


def compare(path):
    if not filecmp.cmp(path, ROOT / "Data/Language" / path.name, shallow=False):
        raise ValueError(f"Different export: {path.name}")
    print("OK", path.name, flush=True)


def run():
    with tempfile.TemporaryDirectory() as tmp:
        stage = Path(tmp)
        data = stage / "Data/Language"
        data.mkdir(parents=True)
        tools = stage / "Tools/Language"
        shutil.copytree(LANG, tools)
        checkpoints = stage / "build/context"
        shutil.copytree(FILES / "context", checkpoints)
        subprocess.run([sys.executable, "-B", tools / "Context/export.py"], check=True)
        for name in ("context.kbc", "Context.mlmodel"):
            compare(data / name)

        memory = FILES / "v19/memory"
        for name in ("chars", "terms"):
            shutil.copyfile(memory / name, data / name)
        import torch
        sys.path.insert(0, str(tools / "Memory19"))
        import train
        if not torch.backends.mps.is_available():
            raise RuntimeError("This export needs Apple MPS. CPU quantization differs from the release.")
        torch.set_num_threads(3)
        net = train.Model().to("mps")
        net.load_state_dict(torch.load(memory / "checkpoint.pt", map_location="cpu", weights_only=True))
        train.export(net.eval(), data)
        compare(data / "memory.kbm")
        subprocess.run([sys.executable, "-B", tools / "Expert/pack.py", FILES / "v19/expert",
                        data / "expert.kbe"], check=True)
        compare(data / "expert.kbe")
        (stage / "build/v4").mkdir()
        (stage / "build/v4/topics.bin").symlink_to(FILES / "v4/topics.bin")
        subprocess.run([sys.executable, "-B", tools / "InitialsGrammar/extend.py",
                        FILES / "v12/frozen/domains.kba", "--output", data / "domains.kba"], check=True)
        compare(data / "domains.kba")
        # Recall/train.py packs both independently trained networks into KBF3.
        general = (FILES / "v12/fusion/fusion.kbf").read_bytes()
        expanded = (FILES / "v13/rebuild/fusion.kbf").read_bytes()
        if (general[:4], len(general), expanded[:4], len(expanded)) != (b"KBF1", 2184, b"KBF2", 3208):
            raise ValueError("Unexpected component weights for fusion.kbf")
        (data / "fusion.kbf").write_bytes(b"KBF3" + expanded[4:] + general[4:])
        compare(data / "fusion.kbf")
        subprocess.run([sys.executable, "-B", tools / "LocalQwen/check.py", FILES / "v19/fusion/teacher.tsv",
                        FILES / "v19/qwen/teacher-scores.tsv"], check=True)
        distill = stage / "distill"
        distill.mkdir()
        for name in ("teacher.tsv", "features"):
            (distill / name).symlink_to(FILES / "v19/fusion" / name)
        subprocess.run([sys.executable, "-B", tools / "Fusion19/train.py", distill,
                        FILES / "v19/qwen/teacher-scores.tsv"], check=True)
        compare(distill / "mix.kbj")


if __name__ == "__main__":
    run()
