#!/usr/bin/env python3
"""Copies ffmpeg, ffprobe, gs, pngquant, cwebp and pages2html with their Homebrew libraries into <App>/Contents/Helpers,
rewrites the library paths and signs everything locally. Afterwards the app no longer needs Homebrew."""
import os, re, json, shutil, subprocess, sys, glob
from concurrent.futures import ThreadPoolExecutor

app = sys.argv[1]
H = os.path.join(app, "Contents/Helpers")
BIN, LIB = os.path.join(H, "bin"), os.path.join(H, "lib")
os.makedirs(BIN, exist_ok=True); os.makedirs(LIB, exist_ok=True)
TOOLS = ["ffmpeg", "ffprobe", "gs", "pngquant", "cwebp", "pages2html"]

def refs(path):
    out = subprocess.run(["otool", "-L", path], capture_output=True, text=True, check=True).stdout.splitlines()[1:]
    return [l.strip().split(" (")[0] for l in out]

def rpaths(path):
    out = subprocess.run(["otool", "-l", path], capture_output=True, text=True).stdout.splitlines()
    return [out[i + 2].split()[1] for i, l in enumerate(out) if "LC_RPATH" in l]

def resolve(ref, owner):
    if ref.startswith("/opt/homebrew"): return os.path.realpath(ref)
    if ref.startswith("@rpath/"):
        for rp in rpaths(owner):
            rp = rp.replace("@loader_path", os.path.dirname(owner))
            c = os.path.join(rp, ref[7:])
            if os.path.exists(c): return os.path.realpath(c)
    if ref.startswith("@loader_path/"):
        c = os.path.join(os.path.dirname(owner), ref[13:])
        if os.path.exists(c): return os.path.realpath(c)
    return None

copied = {}  # source -> name in lib
def pack(src_real):
    """copies a library (recursively) and returns its name"""
    name = os.path.basename(src_real)
    if src_real in copied: return copied[src_real]
    copied[src_real] = name
    dst = os.path.join(LIB, name)
    shutil.copy2(src_real, dst); os.chmod(dst, 0o755)
    fix(dst, src_real, "@loader_path/")
    subprocess.run(["install_name_tool", "-id", "@loader_path/" + name, dst], check=True, stderr=subprocess.DEVNULL)
    return name

def fix(dst, original, prefix):
    for r in refs(original):
        real = resolve(r, original)
        if real and real.startswith("/opt/homebrew"):
            n = pack(real)
            subprocess.run(["install_name_tool", "-change", r, prefix + n, dst], check=True, stderr=subprocess.DEVNULL)
    for rp in rpaths(original):
        subprocess.run(["install_name_tool", "-delete_rpath", rp, dst], stderr=subprocess.DEVNULL)

for t in TOOLS:
    src = os.path.realpath(shutil.which(t, path="/opt/homebrew/bin"))
    dst = os.path.join(BIN, t)
    shutil.copy2(src, dst); os.chmod(dst, 0o755)
    fix(dst, src, "@loader_path/../lib/")

# Ghostscript's resources, from the same version as the copied gs. Without fonts/: the old URW fonts (8.11)
# that Fontmap.GS no longer points to, Resource/Font has their current versions.
gs_share = os.path.join(os.path.dirname(os.path.dirname(os.path.realpath(shutil.which("gs", path="/opt/homebrew/bin")))), "share/ghostscript")
shutil.copytree(gs_share, os.path.join(app, "Contents/Resources/ghostscript"), dirs_exist_ok=True, ignore=lambda d, n: ["fonts"] if d == gs_share else [])

def formula_rb(f, j):
    """The formula's Ruby source for the "Also:" lines: from the local tap, or from GitHub (Homebrew without homebrew-core).
    Only optional here, source-archive.py loads it again and stops if that fails."""
    rb = subprocess.run(["brew", "cat", f], capture_output=True, text=True).stdout
    if rb: return rb
    try:
        url = f"https://raw.githubusercontent.com/Homebrew/homebrew-core/{j['tap_git_head']}/{j['ruby_source_path']}"
        return subprocess.run(["curl", "-fsSL", "--retry", "3", url], capture_output=True, text=True, check=True).stdout
    except Exception as e:
        print("  no formula for", f, e); return ""

def source_url(s):
    """Download link for the upstream source: git checkouts (like x264) as an archive of exactly that revision"""
    url, rev = s["url"], s.get("revision")
    if url.endswith(".git") and rev:
        base = url[:-4]
        if "github.com" in base: return f"{base}/archive/{rev}.tar.gz"
        return f"{base}/-/archive/{rev}/{base.split('/')[-1]}-{rev}.tar.gz"   # GitLab (code.videolan.org)
    return url

# Ship the licenses of all bundled packages (GPL/AGPL require it) and write an overview
LIC = os.path.join(app, "Contents/Resources/Licenses")
os.makedirs(LIC, exist_ok=True)
sources = [os.path.realpath(shutil.which(t, path="/opt/homebrew/bin")) for t in TOOLS] + list(copied)
formulas = {}
for src in sources:
    parts = src.split("/")
    if "Cellar" in parts:
        i = parts.index("Cellar")
        formulas[parts[i + 1]] = "/".join(parts[:i + 3])
rows = []
# asked for all packages at once: every call of brew takes seconds
info = {j["name"]: j for j in json.loads(subprocess.run(["brew", "info", "--json=v2", *formulas], capture_output=True, text=True, check=True).stdout)["formulae"]}
with ThreadPoolExecutor(8) as pool:
    recipes = dict(zip(formulas, pool.map(lambda f: formula_rb(f, info[f]), formulas)))
for f, d in sorted(formulas.items()):
    files = [x for x in os.listdir(d) if any(k in x.lower() for k in ("licen", "copying", "notice", "copyright"))]
    # some packages (leptonica) only have the license in their README
    files = files or [x for x in os.listdir(d) if x.lower() in ("readme", "readme.md", "readme.txt")]
    if not files:
        print("No license text for", f); sys.exit(1)
    os.makedirs(os.path.join(LIC, f), exist_ok=True)
    for x in files:
        shutil.copy2(os.path.join(d, x), os.path.join(LIC, f, x))
    j = info[f]
    url = source_url(j["urls"]["stable"])
    installed = os.path.basename(d).split("_")[0]
    stable = j["versions"]["stable"]
    if stable != installed:   # source for the bundled version (also in tags without dots, like gs10081)
        url = url.replace(stable, installed).replace(stable.replace(".", ""), installed.replace(".", ""))
    also = re.findall(r'resource "[^"]+" do\s*\n\s*url "([^"]+)"', recipes[f])
    rows.append((f, os.path.basename(d), j.get("license") or "?", j.get("homepage") or "", url, also))
with open(os.path.join(LIC, "Overview.txt"), "w") as out:
    out.write("Isomer is free software under the GPL-3.0 (LICENSE in this folder), source: https://github.com/zzuuuiii/isomer\n\n")
    out.write("It contains these free programs and libraries, built by Homebrew and unchanged apart from their library paths.\n")
    out.write("License texts are in the folders of the same name. The complete source code of these exact versions,\n")
    out.write("including the Homebrew build recipes, is attached to every release as Isomer-Source.zip:\n")
    out.write("https://github.com/zzuuuiii/isomer/releases\n")
    out.write("Upstream source for each package: under Source.\n\n")
    for f, v, l, h, u, also in rows:
        out.write(f"{f} {v}\n  License: {l}\n  Website: {h}\n  Source: {u}\n")
        # extra files the formula builds with (libraries, fonts, test data), also in the same folder of Isomer-Source.zip
        for r in also:
            out.write(f"  Also: {r.rstrip('/').split('/')[-1]} ({r})\n")
        out.write("\n")
shutil.copy2(os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "LICENSE"), os.path.join(LIC, "LICENSE"))
print(f"Licenses: {len(rows)} packages")

# Check: nothing may point to Homebrew anymore
bad = [(f, r) for f in glob.glob(BIN + "/*") + glob.glob(LIB + "/*") for r in refs(f) if "/opt/homebrew" in r or r.startswith("@rpath")]
if bad:
    print("Remaining Homebrew references:", bad[:5]); sys.exit(1)
def finish(f):
    # without local symbols (debugging only), then signed again
    subprocess.run(["strip", "-x", f], check=True, capture_output=True)
    subprocess.run(["codesign", "-f", "-s", "-", f], check=True, capture_output=True)
with ThreadPoolExecutor(8) as pool:
    list(pool.map(finish, glob.glob(LIB + "/*") + glob.glob(BIN + "/*")))
print(f"Helpers: {len(TOOLS)} programs, {len(copied)} libraries")
