#!/usr/bin/env python3
"""Tłumaczenia dismena. Źródło: i18n/strings.json (klucz = tekst polski, wartości de i en).

  build/i18n.py lproj <Resources>   tworzy pl/de/en.lproj/Localizable.strings
  build/i18n.py check               kompiluje źródła i sprawdza, czy każdy tekst z kodu ma de i en
"""
import glob, json, os, re, subprocess, sys, tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
T = json.load(open(os.path.join(ROOT, "i18n/strings.json"), encoding="utf-8"))
SKIP = re.compile(r"^(%@|%lld|[\s.%]|dismena)*$")   # bez słów do tłumaczenia


def esc(s):
    return s.replace("\\", "\\\\").replace('"', '\\"').replace("\n", "\\n")


def lproj(out):
    for lang in ("pl", "de", "en"):
        d = os.path.join(out, f"{lang}.lproj"); os.makedirs(d, exist_ok=True)
        with open(os.path.join(d, "Localizable.strings"), "w", encoding="utf-8") as f:
            for k, v in sorted(T.items()):
                f.write(f'"{esc(k)}" = "{esc(k if lang == "pl" else v[lang])}";\n')


def errors(used):
    bad = [f"brak tłumaczenia: {k!r}" for k in sorted(used) if k not in T and not SKIP.match(k)]
    bad += [f"nieużywany klucz: {k!r}" for k in sorted(T) if k not in used]
    for k, v in T.items():
        for lang in ("de", "en"):
            t = v.get(lang, "")
            if not t.strip():
                bad.append(f"{lang} puste: {k!r}")
            elif t.count("%@") != k.count("%@"):
                bad.append(f"{lang} inna liczba %@: {k!r}")
    for p in glob.glob(os.path.join(ROOT, "changelog/*.json")):
        j = json.load(open(p, encoding="utf-8"))
        if not j.get("date") or len({len(j.get(l, [])) for l in ("pl", "de", "en")}) != 1 or not j.get("pl"):
            bad.append(f"changelog bez 3 języków: {os.path.basename(p)}")
    return bad


def check():
    with tempfile.TemporaryDirectory() as d:
        sd = os.path.join(d, "sd"); os.makedirs(sd)
        r = subprocess.run(["swift", "build", "--package-path", ROOT, "--scratch-path", os.path.join(d, "b"), "-Xswiftc", "-emit-localized-strings",
                            "-Xswiftc", "-emit-localized-strings-path", "-Xswiftc", sd], capture_output=True, text=True)
        if r.returncode:
            sys.exit("STOP: kompilacja nieudana\n" + r.stdout[-2000:])
        used = {e["key"] for p in glob.glob(sd + "/*.stringsdata") for t in json.load(open(p))["tables"].values() for e in t}
    if len(used) < 100:
        sys.exit(f"STOP: kompilator podał tylko {len(used)} tekstów, coś jest nie tak")
    bad = errors(used)
    if bad:
        sys.exit("\n".join(bad))
    print(f"OK: {len(T)} tekstów, pl/de/en")


if __name__ == "__main__":
    if len(sys.argv) == 3 and sys.argv[1] == "lproj":
        lproj(sys.argv[2])
    elif sys.argv[1:] == ["check"]:
        check()
    else:
        sys.exit(__doc__)
