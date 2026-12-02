"""RAM / CPU can be UNLIMITED on a VPS (disk is always limited).

The bot sends cpu / ram as numbers. 0 (or -1, or the words unlimited / unl / max / inf) means UNLIMITED:
  docker / lxd / lxc : no CPU limit and no RAM limit at all - the VPS may use everything the node has.
  kvm                : a VM must have a fixed size, so unlimited = all CPU cores and (node RAM - 1 GB).
"""
import os

WORDS = {"unlimited", "unl", "max", "inf", "infinite", "-1", "0"}


def parse(v):
    """int >= 1, or 0 = unlimited."""
    s = str(v).strip().lower()
    if s in WORDS:
        return 0
    n = int(float(s))
    return n if n > 0 else 0


def kvm_size(cpu, ram):
    """KVM only: replace 0 (unlimited) by the biggest VM this node can hold."""
    if cpu == 0:
        cpu = os.cpu_count() or 1
    if ram == 0:
        try:
            total = next(int(l.split()[1]) for l in open("/proc/meminfo") if l.startswith("MemTotal"))
            ram = max(1, total // 1024 ** 2 - 1)
        except Exception:
            ram = 1
    return cpu, ram
