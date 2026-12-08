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
import json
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

    # default-theme/ phải ở NGOÀI omni.ja vòng đầu — kiểm tra không gom nhầm.
    if os.path.isdir(os.path.join(dist_bin, "default-theme")):
        print("NOTE: dist/bin/default-theme exists; it stays OUTSIDE omni.ja (first round).")

    out_path = os.path.abspath(args.output)
    os.makedirs(os.path.dirname(out_path), exist_ok=True)

    files_written = []
    total_uncompressed = 0
    try:
        writer = JarWriter(out_path, compress=True)
    except TypeError:
        # Một số bản JarWriter không nhận compress= — thử signature tối giản.
        writer = JarWriter(out_path)
    try:
        for dirname in included_dirs:
            root = os.path.join(dist_bin, dirname)
            for dirpath, dirnames, filenames in os.walk(root):
                dirnames.sort()
                for name in sorted(filenames):
                    src = os.path.join(dirpath, name)
                    arcname = os.path.relpath(src, dist_bin).replace(os.sep, "/")
                    # JarWriter.add nhận (arcname, file path) ở các bản
                    # mozpack thường gặp; nếu signature khác, lỗi sẽ hiện rõ.
                    try:
                        writer.add(arcname, src)
                    except TypeError:
                        with open(src, "rb") as f:
                            writer.add(arcname, f)
                    files_written.append(arcname)
                    total_uncompressed += os.path.getsize(src)
    finally:
        writer.close()

    manifest = {
        "tool": "stage-omnijar.py (B.6 trial)",
        "source_dist_bin": os.path.abspath(dist_bin),
        "mozpack_from": os.path.abspath(mozpack_pkg),
        "included_dirs": included_dirs,
        "missing_dirs": missing_dirs,
        "default_theme": "outside omni.ja (first round)",
        "files": len(files_written),
        "total_uncompressed_bytes": total_uncompressed,
        "omni_ja_bytes": os.path.getsize(out_path),
        "sample_files": files_written[:20],
    }
    manifest_path = os.path.join(os.path.dirname(out_path), "omni.manifest.json")
    with open(manifest_path, "w") as f:
        json.dump(manifest, f, indent=2, sort_keys=True)
        f.write("\n")
    print(f"Wrote {out_path} ({manifest['omni_ja_bytes']} bytes, {len(files_written)} files)")
    print(f"Manifest: {manifest_path}")
    print("NEXT: test on a real TrollStore device — if the engine cannot load")
    print("this omni.ja, STOP the packaging-only trial and move GRE/XRE fixes to C.4.")
    return 0


if __name__ == "__main__":
    sys.exit(main())
