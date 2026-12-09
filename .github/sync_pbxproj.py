#!/usr/bin/env python3
"""编译前把磁盘上新增的 .swift 文件同步登记到 Xcode 工程（幂等）。

传统 project.pbxproj 不会自动发现新文件；漏登记会导致
"cannot find 'XXX' in scope" 以及一连串级联编译错误。
本脚本只补登记缺失文件；若全部已登记则原样退出，不改动 pbxproj。
"""
from __future__ import annotations

import pathlib
import re
import sys


def insert_after(text: str, start_marker: str, sub_marker: str, lines: list[str]) -> str:
    start = text.find(start_marker)
    if start < 0:
        raise SystemExit("sync_pbxproj: marker not found: " + start_marker)
    pos = text.find(sub_marker, start)
    if pos < 0:
        raise SystemExit("sync_pbxproj: sub marker not found: " + sub_marker)
    pos += len(sub_marker)
    return text[:pos] + "".join(lines) + text[pos:]


def insert_before(text: str, marker: str, lines: list[str]) -> str:
    pos = text.find(marker)
    if pos < 0:
        raise SystemExit("sync_pbxproj: marker not found: " + marker)
    return text[:pos] + "".join(lines) + text[pos:]


def main() -> int:
    root = pathlib.Path(sys.argv[1] if len(sys.argv) > 1 else ".").resolve()
    projs = list(root.glob("*.xcodeproj"))
    if not projs:
        print("sync_pbxproj: no .xcodeproj found, skip")
        return 0
    pbx = projs[0] / "project.pbxproj"
    src = root / "AnzeListeningApp"
    if not pbx.is_file() or not src.is_dir():
        print("sync_pbxproj: project.pbxproj or source dir missing, skip")
        return 0

    text = pbx.read_text(encoding="utf-8")

    # 已登记的 swift 文件（path 可能带子目录），按文件名比对
    existing = {
        pathlib.PurePosixPath(p.strip()).name
        for p in re.findall(r"\bpath\s*=\s*([^;]*?\.swift)\s*;", text)
    }
    disk = sorted(p.name for p in src.rglob("*.swift"))
    missing = [name for name in disk if name not in existing]
    if not missing:
        print("sync_pbxproj: all %d .swift files already registered, no change" % len(disk))
        return 0

    used = set(re.findall(r"\b([0-9A-F]{24})\b", text))
    counter = [9000]

    def fresh(prefix: str) -> str:
        while True:
            candidate = "%s%023d" % (prefix, counter[0])
            counter[0] += 1
            if candidate not in used:
                used.add(candidate)
                return candidate

    builds, refs, groups, sources = [], [], [], []
    for name in missing:
        hit = next(p for p in src.rglob(name) if p.name == name)
        # 挂到根 group（无 path），所以路径相对工程根目录
        rel = "AnzeListeningApp/" + hit.relative_to(src).as_posix()
        path_value = rel if " " not in rel else '"%s"' % rel
        c_id, d_id = fresh("C"), fresh("D")
        refs.append(
            '\t\t%s /* %s */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; '
            'path = %s; sourceTree = "<group>"; };\n' % (c_id, name, path_value)
        )
        builds.append(
            '\t\t%s /* %s in Sources */ = {isa = PBXBuildFile; fileRef = %s /* %s */; };\n'
            % (d_id, name, c_id, name)
        )
        groups.append('\t\t\t\t%s /* %s */,\n' % (c_id, name))
        sources.append('\t\t\t\t%s /* %s in Sources */,\n' % (d_id, name))

    text = insert_before(text, "/* End PBXBuildFile section */", builds)
    text = insert_before(text, "/* End PBXFileReference section */", refs)
    text = insert_after(text, "/* Begin PBXGroup section */", "children = (\n", groups)
    text = insert_after(text, "/* Begin PBXSourcesBuildPhase section */", "files = (\n", sources)
    pbx.write_text(text, encoding="utf-8")

    print("sync_pbxproj: registered %d new file(s): %s" % (len(missing), ", ".join(missing)))
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
