#!/usr/bin/env python3
"""Swift macOS 壳的下载 worker（第一步：继续复用 Python 下载核心）。

由 `DownloadService` 用系统 Python 启动。stdout 每行输出一个 JSON 事件：
  {"event":"progress","current":N,"total":M}
  {"event":"done","output":"/path/to/file"}
  {"event":"error","message":"..."}
"""
import json
import sys
from pathlib import Path

# py2app 时代把 core 放进 bundle；Swift 版同样把 core 作为 folder resource 复制到 worker 旁边
HERE = Path(__file__).resolve().parent
if str(HERE) not in sys.path:
    sys.path.insert(0, str(HERE))

from core.downloader import M3U8Downloader  # noqa: E402


def emit(**payload):
    print(json.dumps(payload, ensure_ascii=False), flush=True)


def main():
    if len(sys.argv) < 3:
        emit(event="error", message="参数不足：需要 url 和 title")
        return 2
    url, title = sys.argv[1], sys.argv[2]

    def on_progress(current, total):
        emit(event="progress", current=int(current), total=int(total))

    try:
        result, error = M3U8Downloader(url, output_filename=title).run(progress_callback=on_progress)
        if result:
            emit(event="done", output=str(result))
            return 0
        emit(event="error", message=str(error or "下载失败"))
        return 1
    except Exception as exc:
        emit(event="error", message=str(exc))
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
