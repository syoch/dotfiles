#!/usr/bin/env python3
"""WinSCP.ini の Session パスワード / ホスト鍵 / CDCache を復号する。

Usage:
    decode_winscp.py <WinSCP.ini> [--json]

一次情報（winscp 公式ソース）:
  source/core/Security.cpp        SimpleEncryptChar / DecryptPassword
  source/core/SessionData.cpp     GetSessionPasswordEncryptionKey() = UserName + HostName
  source/putty/crypto/rsa.c       rsastr_fmt() = "0x<exponent>,0x<modulus>"
  source/putty/windows/storage.c  hostkey_regname() = "<keytype>@<port>:<host>"
  source/core/RemoteFiles.cpp     TRemoteDirectoryChangesCache::Serialize（先頭 'A' は書式タグ）

注意: 出力は平文資格情報。stdout をログやチャットに貼らないこと。
"""
from __future__ import annotations

import base64
import hashlib
import json
import re
import sys
import urllib.parse

MAGIC = 0xA3
FLAG = 0xFF
INTERNAL, INTERNAL2, EXTERNAL = 0x00, 0x02, 0x01
MAXLEN = 50


def decrypt_password(enc_hex: str, key: str) -> tuple[str, dict]:
    h = enc_hex.strip()
    i = 0

    def nxt() -> int:
        nonlocal i
        if i + 2 > len(h):
            raise ValueError("data exhausted")
        v = int(h[i:i + 2], 16)
        i += 2
        return (~(((v & 0xF0) + (v & 0x0F)) ^ MAGIC)) & 0xFF

    d: dict = {}
    flag = nxt()
    d["flag"] = flag
    if flag == FLAG:
        ver = nxt()
        if ver == INTERNAL:
            length, mode = nxt(), "internal"
        elif ver == INTERNAL2:
            length, mode = (nxt() << 8) + nxt(), "internal2"
        elif ver == EXTERNAL:
            return bytes.fromhex(h[i:]).decode("utf-8", "replace"), {"mode": "external"}
        else:
            return "", {"mode": f"unknown version {ver}"}
    else:
        length, mode = flag, "legacy"
    d["mode"] = mode
    d["length"] = length
    shift = nxt()
    d["shift"] = shift
    i += shift * 2
    buf = bytearray(nxt() for _ in range(length))
    keyb = key.encode()
    d["key_prefix_ok"] = bytes(buf[:len(keyb)]) == keyb
    if flag == FLAG:
        buf = buf[len(keyb):]
    d["total_bytes"] = len(h) // 2
    d["padding_bytes"] = (len(h) - i) // 2
    return buf.decode("utf-8", "replace"), d


def ssh_key_blob(exponent: int, modulus: int) -> tuple[bytes, dict]:
    def mpint(x: int) -> bytes:
        b = x.to_bytes((x.bit_length() + 7) // 8, "big")
        if b[0] & 0x80:
            b = b"\x00" + b
        return len(b).to_bytes(4, "big") + b

    blob = len(b"ssh-rsa").to_bytes(4, "big") + b"ssh-rsa" + mpint(exponent) + mpint(modulus)
    meta = {
        "bits": modulus.bit_length(),
        "e": exponent,
        "b64": base64.b64encode(blob).decode(),
        "sha256": base64.b64encode(hashlib.sha256(blob).digest()).decode().rstrip("="),
        "md5": ":".join(f"{b:02x}" for b in hashlib.md5(blob).digest()),
    }
    return blob, meta


def parse_ini(path: str) -> dict[str, dict[str, str]]:
    secs: dict[str, dict[str, str]] = {}
    cur = None
    with open(path, encoding="utf-8", errors="replace") as f:
        for raw in f.read().replace("\r\n", "\n").split("\n"):
            line = raw.strip()
            if not line:
                continue
            if line.startswith("[") and line.endswith("]"):
                cur = line[1:-1]
                secs.setdefault(cur, {})
            elif "=" in line and cur is not None:
                k, v = line.split("=", 1)
                secs[cur][k] = v
    return secs


def pct(v: str) -> str:
    try:
        return urllib.parse.unquote(v, errors="strict")
    except UnicodeDecodeError:  # CP932 由来の %XX
        return urllib.parse.unquote(v, encoding="cp932", errors="replace")


def main() -> int:
    if len(sys.argv) < 2:
        print(__doc__)
        return 2
    path = sys.argv[1]
    as_json = "--json" in sys.argv
    ini = parse_ini(path)
    out: dict = {"file": path, "sessions": [], "host_keys": [], "cd_cache": []}

    for name, sec in ini.items():
        if not name.startswith("Sessions\\") or "Password" not in sec:
            continue
        host, user = sec.get("HostName", ""), sec.get("UserName", "")
        plain, diag = decrypt_password(sec["Password"], user + host)
        out["sessions"].append({
            "name": name, "host": host, "port": 22, "user": user,
            "password": plain, "diagnostics": diag,
            "remote_dir": sec.get("RemoteDirectory", ""),
            "local_dir": pct(sec.get("LocalDirectory", "")),
        })

    for name, val in ini.get("SshHostKeys", {}).items():
        m = re.match(r"([^@]+)@(\d+):(.+)$", name)
        if not m or "," not in val:
            out["host_keys"].append({"name": name, "raw": val, "parsed": False})
            continue
        e_str, n_str = val.split(",")[:2]
        _, meta = ssh_key_blob(int(e_str, 16), int(n_str, 16))
        out["host_keys"].append({
            "name": name, "keytype": m.group(1), "port": int(m.group(2)),
            "host": m.group(3), "parsed": True, **meta,
        })

    for key, val in ini.get("Configuration\\CDCache", {}).items():
        try:
            raw = bytes.fromhex(val)
        except ValueError:
            continue
        text = raw.decode("utf-8", "replace")
        body = text[1:] if text.startswith("A") else text
        out["cd_cache"].append({
            "session": key,
            "entries": [ln.partition("=")[0] for ln in body.splitlines() if ln.strip()],
        })

    if as_json:
        print(json.dumps(out, ensure_ascii=False, indent=2))
        return 0

    for s in out["sessions"]:
        d = s["diagnostics"]
        print(f"[{s['name']}]")
        print(f"  host={s['host']} port={s['port']} user={s['user']}")
        print(f"  password={s['password']}  (len={len(s['password'])})")
        print(f"  self-check: key_prefix_ok={d.get('key_prefix_ok')} "
              f"len={d.get('length')} total={d.get('total_bytes')}B "
              f"pad={d.get('padding_bytes')}B")
        print(f"  remote_dir={s['remote_dir']}")
        print(f"  local_dir={s['local_dir']}")
    for h in out["host_keys"]:
        if h["parsed"]:
            print(f"[hostkey] {h['name']}  {h['bits']}bit e={h['e']}")
            print(f"  SHA256:{h['sha256']}")
            print(f"  MD5:{h['md5']}")
        else:
            print(f"[hostkey] {h['name']} = {h['raw']} (未解釈)")
    for c in out["cd_cache"]:
        print(f"[cdcache] {c['session']}  {len(c['entries'])} entries")
        for e in c["entries"]:
            print(f"    {e}")
    return 0


if __name__ == "__main__":
    sys.exit(main())
