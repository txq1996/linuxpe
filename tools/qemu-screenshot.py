#!/usr/bin/env python3
"""通过 QMP 给运行中的 QEMU 截图（用于验证控制台字形渲染）。

用法: qemu-screenshot.py <host:port> <输出文件.png>
前提: QEMU 启动时带 -qmp tcp:host:port,server,nowait
"""
import json
import socket
import sys


def qmp(addr, out):
    host, port = addr.rsplit(":", 1)
    s = socket.create_connection((host, int(port)), 10)
    f = s.makefile("rwb")
    f.readline()  # greeting
    f.write(b'{"execute":"qmp_capabilities"}\n')
    f.flush()
    f.readline()
    f.write(json.dumps({
        "execute": "screendump",
        "arguments": {"filename": out, "format": "png"},
    }).encode() + b"\n")
    f.flush()
    print(f.readline().decode().strip())
    s.close()


if __name__ == "__main__":
    if len(sys.argv) < 3:
        print(__doc__)
        sys.exit(1)
    qmp(sys.argv[1], sys.argv[2])
