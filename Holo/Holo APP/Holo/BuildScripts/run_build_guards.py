#!/usr/bin/python3
"""Unified Xcode build-phase guard runner + Debug-only resource copier.

1. Copies DebugResources/ScreenshotSeedPhotos/*.jpg into the app bundle ONLY in Debug builds.
2. Runs ChatView line-weight check + the 5 BuildScripts guards in parallel.
3. In Debug builds, skips redundant full-tree scans when git HEAD + dirty-file mtimes/sizes
   match the last passing stamp (Release/Archive or HOLO_FORCE_GUARDS=1 always runs in full).
"""

import concurrent.futures
import hashlib
import json
import os
import shutil
import subprocess
import sys
import time

HERE = os.path.dirname(os.path.abspath(__file__))
SRCROOT = os.path.dirname(HERE)
STAMP_DIR = "/tmp/holo_dd"

GUARD_SCRIPTS = [
    "view_weight_guard.py",
    "foreach_managed_object_guard.py",
    "test_mount_guard.py",
    "banned_api_guard.py",
    "aesthetic_guard.py",
    "swipe_back_guard.py",
    "mac_privacy_keys_guard.py",
    "ime_textfield_guard.py",
]


def copy_debug_seed_photos():
    """Copy App Store screenshot seed photos only in Debug builds."""
    if os.environ.get("CONFIGURATION") != "Debug":
        return
    target_dir = os.environ.get("TARGET_BUILD_DIR")
    res_sub = os.environ.get("UNLOCALIZED_RESOURCES_FOLDER_PATH")
    if not target_dir or not res_sub:
        return
    src_dir = os.path.join(SRCROOT, "DebugResources", "ScreenshotSeedPhotos")
    if not os.path.isdir(src_dir):
        return
    dst_dir = os.path.join(target_dir, res_sub, "ScreenshotSeedPhotos")
    os.makedirs(dst_dir, exist_ok=True)
    for name in sorted(os.listdir(src_dir)):
        if not name.endswith(".jpg"):
            continue
        src = os.path.join(src_dir, name)
        dst = os.path.join(dst_dir, name)
        src_st = os.stat(src)
        try:
            dst_st = os.stat(dst)
            if dst_st.st_size == src_st.st_size and int(dst_st.st_mtime) == int(src_st.st_mtime):
                continue
        except OSError:
            pass
        shutil.copy2(src, dst)


def check_chatview_weight():
    line_limit = 1800
    path = os.path.join(SRCROOT, "Holo", "Views", "Chat", "ChatView.swift")
    if not os.path.isfile(path):
        return 0, "", ""
    with open(path, "rb") as fp:
        lines = fp.read().count(b"\n")
    if lines > line_limit:
        msg = (
            f"error: ChatView.swift 已达 {lines} 行，突破红线警戒线 {line_limit}"
            "（真机主线程栈溢出三次发作 0917/0923/1022）。"
            "先把存量拆到独立 struct 文件再加代码，见 docs/standards/quality-redlines.md §6\n"
        )
        return 1, "", msg
    return 0, f"ChatView Weight Guard: {lines}/{line_limit} lines", ""


def workspace_fingerprint():
    """Compute a fast fingerprint from git HEAD + status + dirty file mtimes/sizes."""
    try:
        head = subprocess.check_output(
            ["git", "rev-parse", "HEAD"], cwd=SRCROOT, text=True, stderr=subprocess.DEVNULL
        ).strip()
        status = subprocess.check_output(
            ["git", "status", "--porcelain", "-uall", "--", "."], cwd=SRCROOT, text=True, stderr=subprocess.DEVNULL
        )
    except Exception:
        return None
    repo_root = subprocess.run(
        ["git", "rev-parse", "--show-toplevel"], cwd=SRCROOT, capture_output=True, text=True
    )
    root_dir = repo_root.stdout.strip() if repo_root.returncode == 0 else SRCROOT
    h = hashlib.sha1()
    h.update(head.encode("utf-8"))
    h.update(b"\0")
    for line in sorted(status.splitlines()):
        h.update(line.encode("utf-8"))
        rel = line[3:].strip()
        if " -> " in rel:
            rel = rel.split(" -> ")[-1].strip()
        rel = rel.strip('"')
        full = os.path.join(root_dir, rel)
        try:
            st = os.stat(full)
            h.update(f":{st.st_mtime_ns}:{st.st_size}".encode("utf-8"))
        except OSError:
            h.update(b":missing")
        h.update(b"\n")
    return h.hexdigest()


def stamp_path():
    key = hashlib.sha1(os.path.realpath(SRCROOT).encode("utf-8")).hexdigest()[:12]
    return os.path.join(STAMP_DIR, f".guard_green_{key}.json")


def run_script(name):
    path = os.path.join(HERE, name)
    r = subprocess.run([sys.executable, path], cwd=SRCROOT, capture_output=True, text=True)
    return name, r.returncode, r.stdout, r.stderr


def main():
    copy_debug_seed_photos()

    config = os.environ.get("CONFIGURATION", "Debug")
    force = os.environ.get("HOLO_FORCE_GUARDS") == "1" or config != "Debug"
    fp = workspace_fingerprint()
    sp = stamp_path()

    if not force and fp:
        try:
            cached = json.load(open(sp, encoding="utf-8"))
            if cached.get("fingerprint") == fp:
                print("Build Guards: 源码与守门配置未变更，复用上次绿灯结果")
                return
        except (OSError, ValueError):
            pass

    t0 = time.time()
    failed = False

    with concurrent.futures.ThreadPoolExecutor(max_workers=len(GUARD_SCRIPTS) + 1) as pool:
        chat_future = pool.submit(check_chatview_weight)
        script_futures = [pool.submit(run_script, s) for s in GUARD_SCRIPTS]

        rc, out, err = chat_future.result()
        if out:
            print(out.strip())
        if err:
            print(err.strip(), file=sys.stderr)
        if rc != 0:
            failed = True

        for fut in script_futures:
            _name, src, sout, serr = fut.result()
            if sout.strip():
                print(sout.strip())
            if serr.strip():
                print(serr.strip(), file=sys.stderr)
            if src != 0:
                failed = True

    if failed:
        sys.exit(1)

    if fp:
        try:
            os.makedirs(STAMP_DIR, exist_ok=True)
            with open(sp, "w", encoding="utf-8") as f:
                json.dump({"fingerprint": fp, "elapsed": round(time.time() - t0, 2)}, f)
        except OSError:
            pass
    print(f"Build Guards: 全部通过（并行用时 {time.time() - t0:.2f}s）")


if __name__ == "__main__":
    main()
