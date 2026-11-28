#!/usr/bin/env python3
"""
iPhone'dan bilgisayara aktarılmış fotoğraflar içindeki kopyaları bulur.

İki tür kopya tespit edilir:
  1. Birebir aynı dosyalar      -> SHA-256 ile (bayt bayt aynı)
  2. Görsel olarak aynı fotoğraf -> dHash (yeniden kaydedilmiş, sıkıştırılmış,
                                    yeniden boyutlandırılmış kopyalar)

Kullanım:
    python3 find_duplicates.py ~/Pictures/iPhone
    python3 find_duplicates.py ~/Pictures/iPhone --threshold 3
    python3 find_duplicates.py ~/Pictures/iPhone --exact-only
    python3 find_duplicates.py ~/Pictures/iPhone --move-to ~/Desktop/kopyalar

HEIC (iPhone'un varsayılan formatı) desteği için:
    pip install pillow pillow-heif
"""

from __future__ import annotations

import argparse
import hashlib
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
    parser.add_argument("--threshold", type=int, default=5,
                        help="Benzerlik toleransı (0 = birebir aynı görüntü, varsayılan 5)")
    parser.add_argument("--exact-only", action="store_true",
                        help="Sadece bayt bayt aynı dosyaları bul")
    parser.add_argument("--move-to", type=Path,
                        help="Fazla kopyaları bu klasöre taşı (orijinaller yerinde kalır)")
    args = parser.parse_args()

    if not args.folder.is_dir():
        sys.exit(f"Klasör bulunamadı: {args.folder}")

    files = find_images(args.folder)
    print(f"{len(files)} fotoğraf bulundu: {args.folder}\n")

    groups = group_exact(files) if args.exact_only else group_similar(files, args.threshold)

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
