#!/usr/bin/env python3
"""检查 CI 渲染出来的页面截图有没有「陈旧帧」重复。

背景：run 451 的产物里 `03-assets-dark.png` 与 `04-claims-dark.png` 的 SHA-256
完全相同——渲染器抓帧时拿到了上一屏的旧内容，页面看起来正常其实是错的。
`ScreenshotRendererTests` 已加抓帧重试与 manifest WARN 行，本脚本是**下载产物之后**
的最后一层人工兜底：不用打开图片，直接按哈希找重复。

用法：

    python check-screenshots.py <截图目录> [--manifest manifest.txt] [--expect 20]

判定规则：

1. 任意两张 PNG 的 SHA-256 相同 → 判为重复（退出码 1）；
2. manifest.txt 里出现 `WARN` 行 → 原样打印（渲染器自己记录的抓帧告警）；
3. PNG 数量与 `--expect` 不一致 → 提示（退出码 2，可选检查）；
4. 缺 manifest.txt 只提示，不算失败。

只依赖标准库（hashlib / argparse / pathlib），Windows 与 macOS 都能直接跑。
"""

from __future__ import annotations

import argparse
import hashlib
import sys
from collections import defaultdict
from pathlib import Path


def sha256_of(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> int:
    ap = argparse.ArgumentParser(description="按哈希检查截图是否重复（陈旧帧）")
    ap.add_argument("dir", type=Path, help="截图目录（CI 产物解压后的目录）")
    ap.add_argument("--manifest", type=Path, default=None, help="manifest.txt 路径，默认 <dir>/manifest.txt")
    ap.add_argument("--expect", type=int, default=0, help="期望的 PNG 数量；0 表示不检查")
    args = ap.parse_args()

    root: Path = args.dir
    if not root.is_dir():
        print(f"[FAIL] 目录不存在：{root}")
        return 2

    pngs = sorted(p for p in root.rglob("*.png") if p.is_file())
    if not pngs:
        print(f"[FAIL] 目录里没有 PNG：{root}")
        return 2

    by_hash: dict[str, list[Path]] = defaultdict(list)
    for p in pngs:
        by_hash[sha256_of(p)].append(p)

    dup_groups = [v for v in by_hash.values() if len(v) > 1]

    manifest = args.manifest or (root / "manifest.txt")
    warn_lines: list[str] = []
    if manifest.is_file():
        for line in manifest.read_text(encoding="utf-8", errors="replace").splitlines():
            if "WARN" in line:
                warn_lines.append(line.strip())
    else:
        print(f"[WARN] 没找到 manifest.txt（{manifest}），跳过告警检查")

    print(f"PNG 数量：{len(pngs)}（不同哈希 {len(by_hash)}）")
    for group in dup_groups:
        names = " / ".join(str(p.relative_to(root)).replace("\\", "/") for p in group)
        print(f"[FAIL] 内容完全相同的截图：{names}（sha256 {sha256_of(group[0])[:12]}…）")
    for line in warn_lines:
        print(f"[WARN] manifest：{line}")
    if args.expect and len(pngs) != args.expect:
        print(f"[WARN] PNG 数量 {len(pngs)} 与期望 {args.expect} 不一致")

    if dup_groups:
        print(f"结论：发现 {len(dup_groups)} 组重复截图，疑似陈旧帧。")
        return 1
    if args.expect and len(pngs) != args.expect:
        print(f"结论：PNG 数量异常（{len(pngs)}/{args.expect}），不满足截图验收。")
        return 2
    print("结论：没有重复截图。")
    return 0


if __name__ == "__main__":
    sys.exit(main())
