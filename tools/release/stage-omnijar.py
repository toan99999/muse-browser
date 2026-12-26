#!/usr/bin/env python3
"""B.6 — Stage runtime Gecko thành omni.ja bằng mozpack (thử nghiệm, opt-in).

Gom chrome/, modules/, moz-src/, actors/... từ Prebuilt Engine (hoặc objdir)
thành omni.ja. Vòng thử đầu: giữ default-theme/ BÊN NGOÀI omni.ja; giữ nguyên
.lproj, PDF.js, Translations, dependentlibs.list, *.ini.

PHỤ THUỘC BẮT BUỘC (GPT): sau B.2, job app-only KHÔNG checkout Gecko source,
nên bộ công cụ mozpack + manifest đóng gói phải lấy từ ĐÚNG Gecko revision
qua prebuilt (thư mục mozpack-tools/ trong gói gecko-prebuilt-<ENGINE_ID>)
hoặc từ objdir vừa build. KHÔNG lấy mozpack mới nhất từ upstream.
Script fail rõ ràng nếu không tìm thấy mozpack đúng revision.

NẾU ENGINE KHÔNG NẠP ĐƯỢC OMNIJA: dừng thử nghiệm packaging-only, chuyển
phần sửa GRE/XRE sang C.4 (không sửa bừa loader trong vòng này).

Cơ sở thử (A.3): chuỗi trong XUL 0.24.1 có đường dẫn dạng omni.ja!/...
(resource://gre, chrome://) — XUL đã bật Omnijar::Init theo chuẩn Mozilla,
không có patch nào của Reynard tắt Omnijar. Chưa chứng minh bằng chạy thực.

CHƯA XÁC MINH:
- Đường dẫn import/class mozpack chính xác cho Gecko 161.0.1
  (engine/firefox trong staging rỗng nên chưa đối chiếu được
  python/mozbuild/mozpack). Script thử `mozpack.mozjar.JarWriter`; nếu
  import/API lệch thì fail với hướng dẫn kiểm tra, KHÔNG fallback lặng lẽ
  sang zipfile (omni.ja sai cấu trúc còn tệ hơn không có omni.ja).
- Danh sách thư mục runtime đầy đủ trong dist/bin (chỉ biết chắc các nhóm
  chrome/, modules/, moz-src/, actors/ từ kế hoạch; script chỉ gom những
  thư mục TỒN TẠI và ghi lại manifest để đối chiếu).
- Hiệu quả dung lượng: GPT hiệu chỉnh — tối đa ~0,20 MB từ CodeResources
  hiện tại + một phần overhead ZIP ~1,06 MB toàn gói; tổng B.4+B.6
  1,5–3,5 MB CHƯA đủ cơ sở. Giá trị chính vòng đầu là chuẩn hóa packaging
  và đo hiệu năng khởi động, không phải con số MB cam kết.

Cách dùng:
  python3 tools/release/stage-omnijar.py --prebuilt-dir engine/prebuilt/gecko-prebuilt-<ENGINE_ID> --output engine/prebuilt/omni.ja
  python3 tools/release/stage-omnijar.py --objdir engine/firefox/obj-aarch64-apple-ios --output engine/prebuilt/omni.ja
Kết quả: omni.ja + omni.manifest.json (danh sách file đã gom) cạnh file output.
"""
import argparse
import hashlib
import io
import json
import types
import zipfile
import os
import sys

# Thư mục runtime gom vào omni.ja (chỉ gom những thư mục TỒN TẠI; ghi lại
# trong omni.manifest.json để đối chiếu sau). default-theme/ CỐ TÌNH ngoài
# danh sách ở vòng đầu (GPT/Gemini chốt).
CANDIDATE_DIRS = [
    "chrome",
    "modules",
    "moz-src",
    "actors",
    "res",
    "defaults",
    "components",
    # opt3test: cac thu muc runtime con thieu trong vong dau (doi chieu
    # .tipa opt2test: localization 110 file, hyphenation 46,
    # contentaccessible 32). Chi gom khi ton tai trong dist/bin.
    "localization",
    "hyphenation",
    "contentaccessible",
    "dictionaries",
]
# File lẻ giữ nguyên trong omni.ja (không loại): .lproj, PDF.js,
# Translations, dependentlibs.list, *.ini — chúng nằm trong các thư mục
# trên và được gom nguyên vẹn, không lọc theo đuôi file.
# Ngoài omni.ja (không gom): default-theme/, XUL, *.dylib, *.ini ở gốc
# dist/bin? — *.ini ở gốc dist/bin KHÔNG gom (giữ ngoài filesystem để
# GRE đọc trực tiếp nếu cần). Xem omni.manifest.json để biết chính xác.


def find_mozpack(prebuilt_dir, objdir):
    """Tìm mozpack của đúng Gecko revision. Trả về đường dẫn thư mục cha
    để đưa vào sys.path (nơi chứa package `mozpack/`), hoặc None."""
    candidates = []
    if prebuilt_dir:
        candidates.append(os.path.join(prebuilt_dir, "mozpack-tools"))
    if objdir:
        candidates.append(os.path.join(objdir, "..", "python", "mozbuild"))
        candidates.append(os.path.join(objdir, "python", "mozbuild"))
    for base in candidates:
        pkg = os.path.join(base, "mozpack")
        if os.path.isdir(pkg) and os.path.isfile(os.path.join(pkg, "__init__.py")):
            return base, pkg
    return None, None


def main():
    parser = argparse.ArgumentParser(description="Stage Gecko runtime into omni.ja (B.6 trial)")
    parser.add_argument("--prebuilt-dir", help="Prebuilt engine dir (gecko-prebuilt-<ENGINE_ID>)")
    parser.add_argument("--objdir", help="Gecko objdir (engine/firefox/obj-aarch64-apple-ios)")
    parser.add_argument("--output", required=True, help="Output omni.ja path")
    args = parser.parse_args()

    if bool(args.prebuilt_dir) == bool(args.objdir):
        print("ERROR: pass exactly one of --prebuilt-dir or --objdir.", file=sys.stderr)
        return 1

    if args.prebuilt_dir:
        dist_bin = os.path.join(args.prebuilt_dir, "dist", "bin")
    else:
        dist_bin = os.path.join(args.objdir, "dist", "bin")
    if not os.path.isdir(dist_bin):
        print(f"ERROR: dist/bin not found at {dist_bin}", file=sys.stderr)
        return 1

    mozpack_base, mozpack_pkg = find_mozpack(args.prebuilt_dir, args.objdir)
    if mozpack_base is None:
        print("ERROR: mozpack for this Gecko revision not found.", file=sys.stderr)
        print("  Expected mozpack-tools/mozpack in the prebuilt engine, or", file=sys.stderr)
        print("  python/mozbuild/mozpack in the Gecko source tree.", file=sys.stderr)
        print("  Do NOT fetch the latest mozpack from upstream (B.6 dependency).", file=sys.stderr)
        print("  CHƯA XÁC MINH: verify the mozpack layout against Gecko 161.0.1 source.", file=sys.stderr)
        return 1
    sys.path.insert(0, mozpack_base)
    # opt3test B5: mozjar.py (Gecko 162) import mozbuild.util.ensure_bytes
    # nhung prebuilt chi chua mozpack-tools/mozpack/ (khong co mozbuild/).
    # ensure_bytes la ham thuan tuy don gian (str -> utf-8 bytes, bytes giu
    # nguyen); cap shim toi thieu nay o tang packaging neu thieu, khong
    # sua prebuilt/engine. Neu mozjar can them dependency khac, import
    # ben duoi van fail ro rang.
    try:
        import mozbuild.util  # noqa: F401
    except ImportError:
        _mozbuild = types.ModuleType("mozbuild")
        _util = types.ModuleType("mozbuild.util")
        def _ensure_bytes(value, encoding="utf-8"):
            if isinstance(value, str):
                return value.encode(encoding)
            return value
        _util.ensure_bytes = _ensure_bytes
        _mozbuild.util = _util
        sys.modules.setdefault("mozbuild", _mozbuild)
        sys.modules.setdefault("mozbuild.util", _util)
        print("NOTE: mozbuild.util not in prebuilt; using minimal ensure_bytes shim.")
    try:
        # CHƯA XÁC MINH: tên class/module chính xác cho 161.0.1.
        # JarWriter là API ghi JAR của mozpack.mozjar; nếu 161.0.1 đổi API,
        # ImportError/AttributeError bên dưới sẽ fail rõ ràng kèm hướng dẫn.
        from mozpack.mozjar import JarWriter
    except ImportError as e:
        print(f"ERROR: cannot import mozpack.mozjar.JarWriter from {mozpack_pkg}: {e}", file=sys.stderr)
        print("  CHƯA XÁC MINH: check python/mozbuild/mozpack/mozjar.py in Gecko 161.0.1", file=sys.stderr)
        print("  for the correct writer class (OmniJarFormatter/JarWriter) and update this script.", file=sys.stderr)
        return 1

    included_dirs = [d for d in CANDIDATE_DIRS if os.path.isdir(os.path.join(dist_bin, d))]
    missing_dirs = [d for d in CANDIDATE_DIRS if d not in included_dirs]
    if not included_dirs:
        print(f"ERROR: none of {CANDIDATE_DIRS} found under {dist_bin}", file=sys.stderr)
        return 1
    print(f"Including dirs: {included_dirs}")
    if missing_dirs:
        print(f"Not present (skipped, recorded in manifest): {missing_dirs}")

    # opt3test B3: default-theme PHAI vao omni.ja kem dong dang ky
    # resource trong chrome.manifest noi bo jar. Khi GRE omnijar nap,
    # nsComponentManager chi doc chrome.manifest trong jar (khong doc
    # ban le), nen theme o ngoai jar se mat dang ky. Nguon theme: thu
    # muc default-theme/ cua prebuilt, hoac toolkit cua Gecko source
    # khi build tu objdir. Thieu thi fail ro rang.
    if args.prebuilt_dir:
        default_theme_src = os.path.join(args.prebuilt_dir, "default-theme")
    else:
        default_theme_src = os.path.join(
            args.objdir, "..", "toolkit", "mozapps", "extensions", "default-theme")
    if not os.path.isfile(os.path.join(default_theme_src, "manifest.json")):
        print(f"ERROR: default-theme not found/empty at {default_theme_src}", file=sys.stderr)
        return 1

    out_path = os.path.abspath(args.output)
    os.makedirs(os.path.dirname(out_path), exist_ok=True)

    # File goc bat buoc trong omni.ja: chrome.manifest (dang ky
    # manifest con + default-theme) va greprefs.js (B2: Preferences
    # nap omni.ja!/greprefs.js truoc defaults/pref; thieu la fail
    # khoi tao pref). default.locale gom neu co.
    chrome_manifest = os.path.join(dist_bin, "chrome.manifest")
    greprefs = os.path.join(dist_bin, "greprefs.js")
    for required in (chrome_manifest, greprefs):
        if not os.path.isfile(required) or os.path.getsize(required) == 0:
            print(f"ERROR: required omni root file missing/empty: {required}", file=sys.stderr)
            return 1
    with open(chrome_manifest, "rb") as f:
        manifest_lines = f.read().splitlines()
    # Bo moi dong resource default-theme cu (vd file:default-theme/)
    # roi ghi dung mot dong mapping tuong doi trong jar.
    manifest_lines = [
        line for line in manifest_lines
        if not line.startswith(b"resource default-theme ")
    ]
    manifest_lines.append(b"resource default-theme default-theme/")
    manifest_bytes = b"\n".join(manifest_lines) + b"\n"

    # Danh sach (arcname, nguon) day du; nguon la duong dan file hoac
    # bytes (chi chrome.manifest da bo sung dong default-theme).
    entries = [("chrome.manifest", manifest_bytes), ("greprefs.js", greprefs)]
    default_locale = os.path.join(dist_bin, "default.locale")
    if os.path.isfile(default_locale):
        entries.append(("default.locale", default_locale))
    # Ngoai le phai giu file le theo OmniJarFormatter.is_resource()
    # (Gecko 162): khong gom vao jar, AddGecko chi xoa file co trong
    # jar nen cac file nay tu dong o lai bundle. Prebuilt
    # engine-3c9b8c16 hien khong co file nao thuoc cac nhom nay
    # (doi chieu checksums.sha256), loc nay la phong thu ve sau.
    loose_exceptions = (
        "chrome/icons/",
        "res/cursors/",
        "res/touchbar/",
        "res/MainMenu.nib/",
        "defaults/pref/channel-prefs.js",
        "defaults/preferences/channel-prefs.js",
    )
    excluded_loose = []
    for dirname in included_dirs:
        root = os.path.join(dist_bin, dirname)
        for dirpath, dirnames, filenames in os.walk(root):
            dirnames.sort()
            for name in sorted(filenames):
                src = os.path.join(dirpath, name)
                arcname = os.path.relpath(src, dist_bin).replace(os.sep, "/")
                if arcname.startswith(loose_exceptions) or (
                    dirname == "components"
                    and not arcname.endswith(".manifest")
                ):
                    excluded_loose.append(arcname)
                    continue
                entries.append((arcname, src))
    if excluded_loose:
        print(f"Keeping loose (omni exceptions): {excluded_loose}")
    for dirpath, dirnames, filenames in os.walk(default_theme_src):
        dirnames.sort()
        for name in sorted(filenames):
            src = os.path.join(dirpath, name)
            arcname = "default-theme/" + os.path.relpath(
                src, default_theme_src).replace(os.sep, "/")
            entries.append((arcname, src))

    def entry_sha256(source):
        if isinstance(source, bytes):
            return hashlib.sha256(source).hexdigest(), len(source)
        digest = hashlib.sha256()
        size = 0
        with open(source, "rb") as f:
            for chunk in iter(lambda: f.read(1024 * 1024), b""):
                digest.update(chunk)
                size += len(chunk)
        return digest.hexdigest(), size

    expected = {}
    total_uncompressed = 0
    for arcname, source in entries:
        if arcname in expected:
            print(f"ERROR: duplicate omni entry {arcname}", file=sys.stderr)
            return 1
        sha, size = entry_sha256(source)
        expected[arcname] = sha
        total_uncompressed += size

    # B1: JarWriter.add(arcname, data) — tham so thu hai la NOI DUNG
    # (file handle rb / bytes), KHONG phai duong dan. Truyen duong dan
    # se ghi chuoi duong dan vao jar ma khong bao loi.
    # JarWriter Gecko 162 khong co close(); __exit__ goi finish()
    # (ghi central directory + dong file). Dung context manager.
    with JarWriter(out_path, compress=True) as writer:
        for arcname, source in entries:
            if isinstance(source, bytes):
                writer.add(arcname, io.BytesIO(source))
            else:
                with open(source, "rb") as f:
                    writer.add(arcname, f)

    # B4: doc lai archive, doi chieu SHA-256 tung entry voi nguon.
    # Lech/thieu/thua entry la fail, khong de AddGecko xoa file le
    # dua tren archive chua chung minh toan ven.
    with zipfile.ZipFile(out_path) as jar:
        actual_names = [n for n in jar.namelist() if not n.endswith("/")]
        if sorted(actual_names) != sorted(expected):
            print("ERROR: omni.ja entry set mismatch vs sources", file=sys.stderr)
            return 1
        for arcname in actual_names:
            data = jar.read(arcname)
            if hashlib.sha256(data).hexdigest() != expected[arcname]:
                print(f"ERROR: omni.ja entry sha256 mismatch: {arcname}", file=sys.stderr)
                return 1

    manifest = {
        "tool": "stage-omnijar.py (B.6 trial, opt3test)",
        "source_dist_bin": os.path.abspath(dist_bin),
        "mozpack_from": os.path.abspath(mozpack_pkg),
        "included_dirs": included_dirs,
        "excluded_loose": excluded_loose,
        "missing_dirs": missing_dirs,
        "default_theme": "inside omni.ja (resource default-theme default-theme/)",
        "files": len(entries),
        "total_uncompressed_bytes": total_uncompressed,
        "omni_ja_bytes": os.path.getsize(out_path),
        "entries": [
            {"arcname": arcname, "sha256": expected[arcname]}
            for arcname, _ in entries
        ],
    }
    manifest_path = os.path.join(os.path.dirname(out_path), "omni.manifest.json")
    with open(manifest_path, "w") as f:
        json.dump(manifest, f, indent=2, sort_keys=True)
        f.write("\n")
    print(f"Wrote {out_path} ({manifest['omni_ja_bytes']} bytes, {len(entries)} files, sha256-verified)")
    print(f"Manifest: {manifest_path}")
    print("NEXT: test on a real TrollStore device — if the engine cannot load")
    print("this omni.ja, STOP the packaging-only trial and move GRE/XRE fixes to C.4.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
