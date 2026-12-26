"""Read a Linux USB path from a mounted disk. Never opens the block device."""
import argparse
import os
from pathlib import Path


def ssp_rates(bos):
    # USB SuperSpeedPlus capability, Sublink Speed Attributes (linux/usb/ch9.h).
    rates = set()
    while len(bos) >= 3:
        size = bos[0]
        if size < 3 or size > len(bos):
            break
        desc, bos = bos[:size], bos[size:]
        if desc[1:3] != b"\x10\x0a" or size < 16:
            continue
        count = (desc[4] & 31) + 1
        for offset in range(12, min(size - 3, 12 + count * 4), 4):
            word = int.from_bytes(desc[offset:offset + 4], "little")
            exponent = (word >> 4) & 3
            rates.add(((word >> 16) & 255) * 1000**exponent / 1e9)
    return sorted(rates)


def main():
    parser = argparse.ArgumentParser(description="查看挂载盘所在 USB 通路及当前协商速率")
    parser.add_argument("mount", type=Path)
    args = parser.parse_args()
    if not args.mount.is_mount():
        parser.error("请指定已挂载的物理盘挂载点")
    dev = args.mount.stat().st_dev
    block = Path(f"/sys/dev/block/{os.major(dev)}:{os.minor(dev)}").resolve()
    nodes = [p for p in reversed(block.parents) if (p / "idVendor").exists()
             and (p / "speed").exists()]
    if not nodes:
        parser.error("未找到直接连接的 USB 磁盘，请检查挂载点，勿使用合并目录")
    for node in nodes:
        speed = float((node / "speed").read_text()) / 1000
        product = node / "product"
        label = product.read_text().strip() if product.exists() else "USB"
        print(f"{node.name}  {label}  {speed:g} Gbit/s")
        try:
            rates = ssp_rates((node / "bos_descriptors").read_bytes())
        except OSError:
            continue
        if rates:
            print("  SSP 描述符列出的单通道速率", " / ".join(f"{r:g}" for r in rates), "Gbit/s")


if __name__ == "__main__":
    main()
