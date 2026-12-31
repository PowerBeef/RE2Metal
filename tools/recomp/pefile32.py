"""Minimal PE32 reader: just enough to load the Resident Evil 2 executables."""
import struct


class Section:
    __slots__ = ("name", "va", "vsize", "raw", "rawsize", "flags")

    def __init__(self, name, va, vsize, raw, rawsize, flags):
        self.name, self.va, self.vsize = name, va, vsize
        self.raw, self.rawsize, self.flags = raw, rawsize, flags

    @property
    def end(self):
        return self.va + max(self.vsize, self.rawsize)

    @property
    def executable(self):
        return bool(self.flags & 0x20000000)


class PE32:
    def __init__(self, path):
        with open(path, "rb") as f:
            self.data = d = f.read()
        if d[:2] != b"MZ":
            raise ValueError(f"{path}: not a Windows executable")
        pe = struct.unpack_from("<I", d, 0x3C)[0]
        if d[pe:pe + 4] != b"PE\0\0":
            raise ValueError(f"{path}: missing PE header")
        nsec = struct.unpack_from("<H", d, pe + 6)[0]
        optsize = struct.unpack_from("<H", d, pe + 20)[0]
        opt = pe + 24
        if struct.unpack_from("<H", d, opt)[0] != 0x10B:
            raise ValueError(f"{path}: not a 32-bit executable")
        self.base = struct.unpack_from("<I", d, opt + 28)[0]
        self.entry = self.base + struct.unpack_from("<I", d, opt + 16)[0]
        self.image_size = struct.unpack_from("<I", d, opt + 56)[0]
        self.dirs = [struct.unpack_from("<II", d, opt + 96 + 8 * i) for i in range(16)]
        self.sections = []
        for i in range(nsec):
            o = opt + optsize + 40 * i
            name = d[o:o + 8].rstrip(b"\0").decode("latin1")
            vsize, va, rawsize, raw = struct.unpack_from("<IIII", d, o + 8)
            flags = struct.unpack_from("<I", d, o + 36)[0]
            self.sections.append(Section(name, self.base + va, vsize, raw, rawsize, flags))
        # Loaded image, exactly as Windows would map it.
        img = bytearray(self.image_size)
        for s in self.sections:
            n = min(s.rawsize, s.vsize) if s.vsize else s.rawsize
            off = s.va - self.base
            img[off:off + n] = d[s.raw:s.raw + n]
        self.image = bytes(img)
        self.imports = self._read_imports()

    def u32(self, va):
        return struct.unpack_from("<I", self.image, va - self.base)[0]

    def u8(self, va):
        return self.image[va - self.base]

    def contains(self, va):
        return self.base <= va < self.base + self.image_size

    def cstr(self, va):
        o = va - self.base
        return self.image[o:self.image.index(b"\0", o)].decode("latin1")

    def _read_imports(self):
        """Returns {iat_va: (dll, name)}; ordinals are named '#n'."""
        out = {}
        rva, _ = self.dirs[1]
        if not rva:
            return out
        d = self.base + rva
        while True:
            ilt, _, _, name, iat = struct.unpack_from("<5I", self.image, d - self.base)
            if not name:
                return out
            dll = self.cstr(self.base + name).rsplit(".", 1)[0].upper()
            t, slot = self.base + (ilt or iat), self.base + iat
            while (v := self.u32(t)):
                fn = f"#{v & 0xFFFF}" if v >> 31 else self.cstr(self.base + v + 2)
                out[slot] = (dll, fn)
                t, slot = t + 4, slot + 4
            d += 20
