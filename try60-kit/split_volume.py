#!/usr/bin/env python3
"""把 root62c.apfs 切成 try60.ps1 要的 21 个包：每包 256 MiB，最后一包 73,924,608 B。

    python3 split_volume.py /home/user/miroassemble/out/root62c.apfs [/home/user/miroassemble/out]

生成的 b00.bin … b20.bin 放进 C:\\Users\\Admin\\miro\\try60\\kit\\。
先整卷核对 sha256，再分包：源文件不对时一个包都不写。
"""
import hashlib
import os
import sys

SRC_BYTES = 5_442_633_728                                  # 1,328,768 块 × 4096
SRC_SHA256 = "01d45248e2f3054615af440c74e10e8e377ff0979ae7c6f1214ae4f6c2be5b75"
CHUNK = 256 * 1024 * 1024                                  # 64 × 4 MiB，try60.ps1 再切成 4 MiB 片
PIECES = -(-SRC_BYTES // CHUNK)                            # 21


def die(msg):
    sys.exit("split_volume: " + msg)


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(8 << 20), b""):
            h.update(b)
    return h.hexdigest()


def main():
    if len(sys.argv) not in (2, 3):
        die("用法: split_volume.py <root62c.apfs> [输出目录]")
    src = sys.argv[1]
    out = sys.argv[2] if len(sys.argv) == 3 else os.path.dirname(os.path.abspath(src))
    if not os.path.isfile(src):
        die("没有这个文件: " + src)

    size = os.path.getsize(src)
    if size != SRC_BYTES:
        die("%s 是 %d 字节，整卷应为 %d 字节：这不是 root62c.apfs" % (src, size, SRC_BYTES))

    print("核对整卷 sha256（5.06 GiB，要读一遍）...", flush=True)
    digest = sha256_file(src)
    if digest != SRC_SHA256:
        die("sha256 是 %s，应为 %s：源文件不对，一个包都没有写" % (digest, SRC_SHA256))
    print("sha256 ok: " + digest)

    os.makedirs(out, exist_ok=True)
    last = SRC_BYTES % CHUNK or CHUNK                      # 末包 73,924,608 B
    with open(src, "rb") as f:
        for i in range(PIECES):
            want = CHUNK if i < PIECES - 1 else last
            b = f.read(want)
            if len(b) != want:
                die("第 %d 包只读到 %d 字节（应为 %d）" % (i, len(b), want))
            p = os.path.join(out, "b%02d.bin" % i)
            with open(p, "wb") as g:
                g.write(b)
            print("%s  %d" % (p, want), flush=True)
        if f.read(1):
            die("源文件还没读完：长度与 %d 不符" % SRC_BYTES)

    print("%d 个包已生成在 %s，合计 %d 字节；把 b00.bin … b%02d.bin 放进 kit\\"
          % (PIECES, out, SRC_BYTES, PIECES - 1))


if __name__ == "__main__":
    main()
