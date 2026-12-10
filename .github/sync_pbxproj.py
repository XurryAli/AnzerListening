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


def ensure_assets(text: str, src: pathlib.Path) -> tuple[str, bool]:
    """保证 Assets.xcassets 被登记进工程，且声明了 AppIcon。

    资产目录不参与 .swift 的逐文件比对，一旦漏登记，编译能过、
    但装到手机上就是个灰白空白图标 —— 所以这里单独兜一层。
    """
    if not (src / "Assets.xcassets").is_dir():
        return text, False

    changed = False
    ref_id, bld_id = "CA0000000000000000000010", "DA0000000000000000000010"

    if "folder.assetcatalog" not in text:
        for i in range(200):
            cand_ref, cand_bld = "CA%022d" % (10 + i), "DA%022d" % (10 + i)
            if cand_ref not in text and cand_bld not in text:
                ref_id, bld_id = cand_ref, cand_bld
                break

        text = insert_before(
            text,
            "/* End PBXBuildFile section */",
            [
                '\t\t%s /* Assets.xcassets in Resources */ = {isa = PBXBuildFile; '
                'fileRef = %s /* Assets.xcassets */; };\n' % (bld_id, ref_id)
            ],
        )
        text = insert_before(
            text,
            "/* End PBXFileReference section */",
            [
                '\t\t%s /* Assets.xcassets */ = {isa = PBXFileReference; '
                'lastKnownFileType = folder.assetcatalog; path = Assets.xcassets; '
                'sourceTree = "<group>"; };\n' % ref_id
            ],
        )

        # 挂到 AnzeListeningApp 组下：该组 path = AnzeListeningApp，
        # 所以子项的 path 只写文件名，不能重复带目录。
        anchor = "\t\t\tpath = AnzeListeningApp;\n"
        pos = text.find(anchor)
        close = text.rfind("\t\t\t);\n", 0, pos) if pos > 0 else -1
        if close > 0:
            text = (
                text[:close]
                + "\t\t\t\t%s /* Assets.xcassets */,\n" % ref_id
                + text[close:]
            )

        text = insert_after(
            text,
            "/* Begin PBXResourcesBuildPhase section */",
            "files = (\n",
            ['\t\t\t\t%s /* Assets.xcassets in Resources */,\n' % bld_id],
        )
        changed = True

    if "ASSETCATALOG_COMPILER_APPICON_NAME" not in text:
        line = "\t\t\t\tASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;\n"
        marker = "\t\t\t\tCODE_SIGN_STYLE = Automatic;\n"
        if marker in text:
            text = text.replace(marker, line + marker)
        else:
            text = insert_before(text, "\t\t\t\tPRODUCT_BUNDLE_IDENTIFIER", [line])
        changed = True

    if changed:
        print("sync_pbxproj: 已补登记 Assets.xcassets / AppIcon")
    return text, changed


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
    changed = False

    # ---- 1. Assets.xcassets / AppIcon ----
    # 资产目录不是 .swift，不会被下面的逻辑覆盖；单独兜一层：
    # 缺登记就补登记，缺 ASSETCATALOG_COMPILER_APPICON_NAME 就补上。
    # 少了任何一项，装到手机上就是那个灰色空白图标。
    text, asset_changed = ensure_assets(text, src)
    changed = changed or asset_changed

    # 已登记的 swift 文件（path 可能带子目录），按文件名比对
    existing = {
        pathlib.PurePosixPath(p.strip()).name
        for p in re.findall(r"\bpath\s*=\s*([^;]*?\.swift)\s*;", text)
    }
    disk = sorted(p.name for p in src.rglob("*.swift"))
    missing = [name for name in disk if name not in existing]
    if not missing:
        if changed:
            pbx.write_text(text, encoding="utf-8")
        else:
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
