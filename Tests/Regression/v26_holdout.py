"""Unseen authors in the verified v19 public cache. No user text, no network."""
from collections import Counter
import json
from unittest.mock import patch
from tempfile import TemporaryDirectory
import sys
from zipfile import ZipFile
import v19_personal as source

c = source.corpus
work = c.ROOT / "build/v26"
ROWS = "02be01b0c18d4b76286849680092498d96cde39d6b679f479c7b28b2ec67f004"


FINGERPRINTS = {
    "lengths": "e198a41967d1e21daa6a46358d9f1ce26982f687ed42638c0e316698f31a4756",
    "audit": "98bf1f551ff7309c32166d1dac42cbf92a0b28293c437e8d7e8895aea59136a1",
    "events": "4cc7e2c6ab8d4405d0022b38b20d254fcedf300363bb54ad1bea70bd11f8118c",
}


def prepare():
    # Reuse the old exclusions, verified source digests and training stream.
    # People with <8 raw answers could not enter the old eight-session trial.
    def select(_):
        original, _ = c.sample(False)
        c.check("v19 rows", c.previous.digest(original), source.ROWS)
        records = c.records
        counts = Counter(r["author_token"] for r in records(False))

        def shorter(_):
            for r in records(False):
                if counts[r["author_token"]] < 8:
                    yield r

        with patch.multiple(c, AUTHORS=17, SESSIONS=4, records=shorter):
            rows, spans = c.sample(False)
        c.check("v26 rows", c.previous.digest(rows), ROWS)
        assert len(spans) == 17
        previous = c.historical

        def history():
            yield from previous()
            yield from (text for _, _, text in original)

        def cache(name, fn):
            file = work / ("holdout-" + name + ".json")
            if not file.exists():
                file.write_text(json.dumps(fn(), separators=(",", ":")))
            c.check(name, c.data.base.file_digest(file), FINGERPRINTS[name])
            return json.loads(file.read_text())

        with TemporaryDirectory(dir=work) as tmp:
            for wheel in ("pypinyin.whl", "thulac.whl"):
                path = c.data.WORK / wheel
                c.check(wheel, c.data.base.file_digest(path), c.data.SOURCES[wheel][1])
                with ZipFile(path) as z:
                    for name in z.namelist():
                        if name.startswith(wheel.split(".")[0] + "/"):
                            z.extract(name, tmp)
            sys.path.insert(0, tmp)
            try:
                with patch.object(c, "historical", history):
                    sizes = cache("lengths", lambda: c.boundaries(rows))
                    audit = cache("audit", lambda: c.audit(rows, sizes))
                    stats = Counter()
                    events = c.events(rows, sizes, audit, stats)
            finally:
                sys.path.pop(0)
        assert len({(a, s) for a, s, *_ in events}) == 68
        c.check("events", c.previous.digest(events), FINGERPRINTS["events"])
        return events, stats

    work.mkdir(exist_ok=True, parents=True)
    with patch.object(c, "prepare", select):
        return source.prepare(False)


if __name__ == "__main__":
    prepare()
