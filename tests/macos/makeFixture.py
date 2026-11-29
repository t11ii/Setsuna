"""Create a long PDF with a distinct searchable label on each page."""
import sys
from pathlib import Path


def write_pdf(path, count):
    first_page = 4
    page_ids = [first_page + 2 * i for i in range(count)]
    kids = " ".join(f"{n} 0 R" for n in page_ids)
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        f"<< /Type /Pages /Count {count} /Kids [{kids}] >>".encode(),
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>",
    ]
    for index, page in enumerate(page_ids, start=1):
        objects.append(
            (f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] "
             f"/Resources << /Font << /F1 3 0 R >> >> /Contents {page + 1} 0 R >>").encode()
        )
        content = f"BT /F1 28 Tf 55 700 Td (Setsuna page {index:03d}) Tj ET\n".encode()
        objects.append(f"<< /Length {len(content)} >>\nstream\n".encode() + content + b"endstream")
    with path.open("xb") as output:
        output.write(b"%PDF-1.4\n")
        offsets = [0]
        for index, obj in enumerate(objects, start=1):
            offsets.append(output.tell())
            output.write(f"{index} 0 obj\n".encode() + obj + b"\nendobj\n")
        xref = output.tell()
        output.write(f"xref\n0 {len(offsets)}\n0000000000 65535 f \n".encode())
        for offset in offsets[1:]:
            output.write(f"{offset:010d} 00000 n \n".encode())
        output.write(f"trailer\n<< /Size {len(offsets)} /Root 1 0 R >>\nstartxref\n{xref}\n%%EOF\n".encode())


if __name__ == "__main__":
    write_pdf(Path(sys.argv[1]), int(sys.argv[2]))
