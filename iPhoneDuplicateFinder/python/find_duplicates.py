#!/usr/bin/env python3
"""
iPhone'dan bilgisayara aktarılmış fotoğraflar içindeki kopyaları bulur.

Modlar:
  isim     (varsayılan) Aynı adı taşıyan numaralı kopyalar:
           IMG_1234.jpg, IMG_1234 (1).jpg, IMG_1234 (2).jpg, "IMG_1234 copy.jpg" ...
           Adı eşleşen dosyaların içeriği de kontrol edilir; yalnızca gerçekten
           aynı kare olanlar kopya sayılır.
  benzer   İsme bakmadan, görsel olarak aynı olan tüm fotoğraflar (dHash).
  birebir  İsme bakmadan, bayt bayt aynı dosyalar (SHA-256).

Kullanım:
    python3 find_duplicates.py ~/Pictures/iPhone
    python3 find_duplicates.py ~/Pictures/iPhone --mode benzer
    python3 find_duplicates.py ~/Pictures/iPhone --move-to ~/Desktop/kopyalar

HEIC (iPhone'un varsayılan formatı) desteği için:
    pip install pillow pillow-heif
"""

from __future__ import annotations

import argparse
import hashlib
import re
import shutil
import sys
from collections import defaultdict
from pathlib import Path

try:
    from PIL import Image, ImageOps
except ImportError:
    sys.exit("Pillow gerekli: pip install pillow")

try:
    from pillow_heif import register_heif_opener

    register_heif_opener()
    HEIC_SUPPORTED = True
except ImportError:
    HEIC_SUPPORTED = False

IMAGE_EXTENSIONS = {".jpg", ".jpeg", ".png", ".heic", ".heif", ".gif", ".bmp", ".tif", ".tiff", ".webp"}


# Dosya adının sonundaki kopya ekleri: " (1)", "(2)", " copy", " copy 2", " kopya", " 2"
COPY_SUFFIX = re.compile(r"(?:\s*\(\d+\)|\s+(?:copy|kopya|kopyası)(?:\s+\d+)?|\s+\d{1,2})+$", re.IGNORECASE)


def name_key(path: Path) -> tuple[str, str]:
    """IMG_1234 (2).JPG -> ("img_1234", ".jpg")"""
    stem = COPY_SUFFIX.sub("", path.stem) or path.stem
    ext = path.suffix.lower().replace(".jpeg", ".jpg").replace(".heif", ".heic")
    return stem.lower(), ext


def has_copy_suffix(path: Path) -> bool:
    return COPY_SUFFIX.search(path.stem) is not None


def sha256_of(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def dhash_of(path: Path) -> tuple[int, float, int] | None:
    """(64 bit dHash, en-boy oranı, piksel sayısı) döndürür; okunamazsa None."""
    try:
        with Image.open(path) as img:
            img = ImageOps.exif_transpose(img)  # telefonun döndürme bilgisini uygula
            width, height = img.size
            small = img.convert("L").resize((9, 8), Image.Resampling.LANCZOS)
            pixels = small.tobytes()  # "L" modunda piksel başına 1 bayt
    except Exception as exc:  # bozuk / desteklenmeyen dosya
        print(f"  ! okunamadı: {path} ({exc})", file=sys.stderr)
        return None

    value = 0
    bit = 0
    for y in range(8):
        for x in range(8):
            if pixels[y * 9 + x] > pixels[y * 9 + x + 1]:
                value |= 1 << bit
            bit += 1
    return value, (width / height if height else 0.0), width * height


def find_images(root: Path) -> list[Path]:
    files = [p for p in root.rglob("*") if p.is_file() and p.suffix.lower() in IMAGE_EXTENSIONS]
    if not HEIC_SUPPORTED and any(p.suffix.lower() in {".heic", ".heif"} for p in files):
        print("Uyarı: HEIC dosyaları var ama pillow-heif kurulu değil; bunlar yalnızca "
              "birebir (SHA-256) karşılaştırılacak. Kurmak için: pip install pillow-heif\n",
              file=sys.stderr)
    return sorted(files)


def group_by_name(files: list[Path], threshold: int) -> tuple[list[list[Path]], list[list[Path]]]:
    """
    Aynı temel ada sahip dosyaları (IMG_1234, IMG_1234 (1), ...) bulur ve içeriklerini
    karşılaştırır. Döndürür: (gerçek kopya grupları, adı aynı ama içeriği farklı gruplar)
    """
    by_name: dict[tuple[str, str], list[Path]] = defaultdict(list)
    for p in files:
        by_name[name_key(p)].append(p)
    candidates = [g for g in by_name.values() if len(g) > 1]

    duplicates: list[list[Path]] = []
    different: list[list[Path]] = []
    for group in candidates:
        info = []
        for p in group:
            d = dhash_of(p)
            info.append((p, sha256_of(p), d[0] if d else None, d[2] if d else 0))

        n = len(info)
        parent = list(range(n))

        def find(x: int) -> int:
            while parent[x] != x:
                parent[x] = parent[parent[x]]
                x = parent[x]
            return x

        for i in range(n):
            for j in range(i + 1, n):
                same_bytes = info[i][1] == info[j][1]
                same_frame = (info[i][2] is not None and info[j][2] is not None
                              and bin(info[i][2] ^ info[j][2]).count("1") <= threshold)
                if same_bytes or same_frame:
                    parent[find(j)] = find(i)

        clusters: dict[int, list[tuple]] = defaultdict(list)
        for i in range(n):
            clusters[find(i)].append(info[i])

        leftovers = []
        for members in clusters.values():
            if len(members) > 1:
                # Saklanacak: numarasız orijinal ad, yoksa en yüksek çözünürlük.
                members.sort(key=lambda e: (has_copy_suffix(e[0]), -e[3], str(e[0])))
                duplicates.append([e[0] for e in members])
            else:
                leftovers.append(members[0][0])
        if leftovers:
            different.append(sorted(leftovers))
    return duplicates, different


def group_exact(files: list[Path]) -> list[list[Path]]:
    # Önce boyuta göre grupla; yalnızca aynı boyuttaki dosyaların hash'ini hesapla.
    by_size: dict[int, list[Path]] = defaultdict(list)
    for p in files:
        by_size[p.stat().st_size].append(p)

    by_hash: dict[str, list[Path]] = defaultdict(list)
    for same_size in by_size.values():
        if len(same_size) < 2:
            continue
        for p in same_size:
            by_hash[sha256_of(p)].append(p)
    return [g for g in by_hash.values() if len(g) > 1]


def group_similar(files: list[Path], threshold: int) -> list[list[Path]]:
    entries = []
    total = len(files)
    for i, p in enumerate(files, 1):
        result = dhash_of(p)
        if result:
            entries.append((p, *result))
        if i % 50 == 0 or i == total:
            print(f"\r  Görüntü analizi: {i}/{total}", end="", file=sys.stderr)
    print(file=sys.stderr)

    n = len(entries)
    parent = list(range(n))

    def find(x: int) -> int:
        while parent[x] != x:
            parent[x] = parent[parent[x]]
            x = parent[x]
        return x

    for i in range(n):
        hi, ri = entries[i][1], entries[i][2]
        for j in range(i + 1, n):
            if bin(hi ^ entries[j][1]).count("1") <= threshold and abs(ri - entries[j][2]) < 0.02:
                a, b = find(i), find(j)
                if a != b:
                    parent[b] = a

    buckets: dict[int, list[tuple]] = defaultdict(list)
    for i in range(n):
        buckets[find(i)].append(entries[i])

    groups = []
    for members in buckets.values():
        if len(members) > 1:
            # En yüksek çözünürlüklü (eşitse en büyük dosya) ilk sırada = saklanacak olan.
            members.sort(key=lambda e: (e[3], e[0].stat().st_size), reverse=True)
            groups.append([e[0] for e in members])
    return groups


def human_size(num: float) -> str:
    for unit in ("B", "KB", "MB", "GB"):
        if num < 1024:
            return f"{num:.1f} {unit}"
        num /= 1024
    return f"{num:.1f} TB"


def main() -> None:
    parser = argparse.ArgumentParser(description="Fotoğraf klasöründeki kopyaları bulur.")
    parser.add_argument("folder", type=Path, help="Taranacak klasör (iPhone'dan aktarılan fotoğraflar)")
    parser.add_argument("--mode", choices=["isim", "benzer", "birebir"], default="isim",
                        help="isim: IMG_1234 (1) gibi numaralı kopyalar (varsayılan); "
                             "benzer: görsel olarak aynı tüm fotoğraflar; birebir: bayt bayt aynı dosyalar")
    parser.add_argument("--threshold", type=int, default=5,
                        help="Görsel tolerans (0 = piksel olarak aynı, varsayılan 5)")
    parser.add_argument("--move-to", type=Path,
                        help="Fazla kopyaları bu klasöre taşı (orijinaller yerinde kalır)")
    args = parser.parse_args()

    if not args.folder.is_dir():
        sys.exit(f"Klasör bulunamadı: {args.folder}")

    files = find_images(args.folder)
    print(f"{len(files)} fotoğraf bulundu: {args.folder}\n")

    different: list[list[Path]] = []
    if args.mode == "isim":
        groups, different = group_by_name(files, args.threshold)
    elif args.mode == "birebir":
        groups = group_exact(files)
    else:
        groups = group_similar(files, args.threshold)

    if different:
        print("Adı eşleşiyor ama İÇERİĞİ FARKLI (başka bir kare) — kopya sayılmadı, dokunulmayacak:")
        for g in different:
            for p in g:
                print(f"  [FARKLI] {p}")
        print()

    if not groups:
        print("Kopya fotoğraf bulunamadı.")
        return

    wasted = 0
    extras: list[Path] = []
    for n, group in enumerate(groups, 1):
        print(f"Grup {n} ({len(group)} dosya):")
        print(f"  [SAKLA] {group[0]}")
        for p in group[1:]:
            size = p.stat().st_size
            wasted += size
            extras.append(p)
            print(f"  [KOPYA] {p}  ({human_size(size)})")
        print()

    print(f"Toplam {len(groups)} grup, {len(extras)} fazla kopya, "
          f"boşaltılabilecek alan: {human_size(wasted)}")

    if args.move_to:
        args.move_to.mkdir(parents=True, exist_ok=True)
        for p in extras:
            target = args.move_to / p.name
            counter = 1
            while target.exists():
                target = args.move_to / f"{p.stem}_{counter}{p.suffix}"
                counter += 1
            shutil.move(str(p), str(target))
        print(f"{len(extras)} kopya şuraya taşındı: {args.move_to}")


if __name__ == "__main__":
    main()
