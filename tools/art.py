"""Takes the pictures for the start screen out of the user's own copy.

They are the game's: they go to GameData/Launcher, which Git ignores.
"""
import struct, zlib
from pathlib import Path


class Picture:
    def __init__(self, width, height, rows):
        self.width, self.height, self.rows = width, height, rows  # rows of RGBA bytes

    def crop(self, x, y, width, height):
        return Picture(width, height, [r[x * 4:(x + width) * 4] for r in self.rows[y:y + height]])

    def above(self, other):
        return Picture(self.width, self.height + other.height, self.rows + other.rows)

    def png(self):
        def chunk(kind, body):
            return struct.pack(">I", len(body)) + kind + body + struct.pack(">I", zlib.crc32(kind + body))
        head = struct.pack(">IIBBBBB", self.width, self.height, 8, 6, 0, 0, 0)
        return b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", head) + chunk(b"IDAT", zlib.compress(b"".join(b"\0" + r for r in self.rows), 9)) + chunk(b"IEND", b"")


def colour(v, clear):
    """15-bit colour to RGBA. Plain zero means "nothing here" in pictures that are drawn over others."""
    return bytes((v & 31) * 255 // 31 for v in (v, v >> 5, v >> 10)) + (b"\0" if clear and v == 0 else b"\xff")


def read_tim(data, clear=False):
    """The first picture of a PlayStation TIM file with 256 colours, the only kind needed here."""
    magic, flags = struct.unpack_from("<II", data)
    if magic != 0x10 or flags != 9:
        raise ValueError("not a TIM picture with 256 colours")
    size, _, _, count, _ = struct.unpack_from("<IHHHH", data, 8)
    palette = [colour(v, clear) for v in struct.unpack_from(f"<{count}H", data, 20)]
    at = 8 + size
    _, _, _, words, height = struct.unpack_from("<IHHHH", data, at)
    width, pixels = words * 2, data[at + 12:]
    if len(pixels) < width * height:
        raise ValueError("the picture is cut short")
    return Picture(width, height, [b"".join([palette[i] for i in pixels[y * width:(y + 1) * width]]) for y in range(height)])


def find(folder, path):
    """Case-insensitive: installed copies differ in case."""
    for part in path.split("/"):
        folder = next((p for p in folder.iterdir() if p.name.lower() == part.lower()), None) if folder.is_dir() else None
        if not folder:
            raise FileNotFoundError(f"{path} is missing from this copy of the game")
    return folder


def launcher(game, out):
    """Pictures for the start screen, a wide version of the game's own PLAYER SELECT."""
    out.mkdir(parents=True, exist_ok=True)
    for name, number in ("leon", 12), ("claire", 13):  # from the Data Gallery; without their thin outline
        art = read_tim(find(game, f"Gallery/ILLUST{number}.dat").read_bytes())
        (out / f"{name}.png").write_bytes(art.crop(2, 2, art.width - 4, art.height - 4).png())
    (out / "frame.png").write_bytes(read_tim(find(game, "Common/Datu/SELECT_W.TIM").read_bytes(), clear=True).png())
    # Things to carry, 40x30 each, six to a row, in the order of their numbers.
    data = find(game, "Common/Datu/itemall.bin").read_bytes()
    sheets = [read_tim(data[at:]).crop(0, 0, 240, 240) for at in (0, 0x10220)]
    (out / "items.png").write_bytes(sheets[0].above(sheets[1]).png())
