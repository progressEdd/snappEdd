package app

// EXIF lift layer (01-03): lifts the camera's APP1/EXIF segment verbatim
// from a LivePhoto MP4's embedded `PANA` atom — or straight out of a plain
// camera JPEG — so saved frames carry byte-identical metadata to what the
// camera wrote (SNAP-04: verbatim = byte-for-byte).
//
// GF9 layout facts, confirmed against the corpus (P1020803.MP4):
//   ftyp | moov[mvhd, trak, trak, udta[PANA]] | free | mdat
// The udta box is padded to exactly 128 KB around the ~131 KB PANA atom;
// the PANA payload contains an embedded JPEG (FFD8 FFE1 ...).
//
// Whole-file reads into memory: GF9 clips are a few MB — trivial.

import "core:fmt"
import "core:os"
import "core:strings"

// ISO base-media box-type fourcc tags (big-endian).
BOX_MOOV :: 0x6d6f6f76 // 'moov'
BOX_UDTA :: 0x75647461 // 'udta'
BOX_PANA :: 0x50414e41 // 'PANA'

// JPEG marker bytes.
JPEG_SOI :: 0xd8 // FFD8 — start of image
JPEG_APP1 :: 0xe1 // FFE1 — APP1 (EXIF) marker

// Returns the complete APP1 segment bytes (FFE1 + 2-byte length + payload,
// payload starting "Exif\0\0") lifted verbatim from the MP4's
// moov/udta/PANA atom's embedded JPEG. Verbatim = byte-for-byte; SNAP-04
// depends on it. nil when no PANA atom or no APP1 inside it.
//
// The returned slice views mp4_data (no copy) — keep the buffer alive.
// Callers cache lookups per clip in the app layer (PANA is ~131 KB, cheap
// to re-read, but the walk is trivial to memoize).
find_pana_app1 :: proc(mp4_data: []u8) -> []u8 {
	ms, me, ok_moov := find_box(mp4_data, 0, len(mp4_data), BOX_MOOV)
	if !ok_moov do return nil
	us, ue, ok_udta := find_box(mp4_data, ms, me, BOX_UDTA)
	if !ok_udta do return nil
	ps, pe, ok_pana := find_box(mp4_data, us, ue, BOX_PANA)
	if !ok_pana do return nil
	return find_jpeg_app1(mp4_data[ps:pe])
}

// Lifts the APP1 segment verbatim out of a JPEG-structured byte stream:
// locate FFD8 (SOI), then the next marker FFE1 (APP1), read the 2-byte
// big-endian segment length L (which counts itself), and return
// FFE1 ++ len16(L) ++ payload(L) — i.e. data[app1 : app1+2+L].
// Works both on plain camera JPGs (APP1 sits right after SOI) and on the
// embedded JPEG inside a PANA payload. nil when not found.
find_jpeg_app1 :: proc(jpeg: []u8) -> []u8 {
	soi := find_pair(jpeg, 0, 0xff, JPEG_SOI)
	if soi < 0 do return nil
	app1 := find_pair(jpeg, soi+2, 0xff, JPEG_APP1)
	if app1 < 0 do return nil
	if app1+4 > len(jpeg) do return nil
	l := int(be_u16(jpeg, app1+2))
	if l < 2 || app1+2+l > len(jpeg) do return nil
	return jpeg[app1 : app1+2+l]
}

// Reads a whole file into memory. GF9 clips are a few MB; PANA ~131 KB.
read_whole_file :: proc(path: string) -> (data: []u8, err: string) {
	f, oerr := os.open(path)
	if oerr != nil do return nil, fmt.aprintf("exif: cannot open %s", path)
	defer os.close(f)
	n, serr := os.file_size(f)
	if serr != nil do return nil, fmt.aprintf("exif: cannot size %s", path)
	data = make([]u8, int(n))
	if int(n) > 0 {
		_, rerr := os.read_full(f, data)
		if rerr != nil do return nil, fmt.aprintf("exif: cannot read %s", path)
	}
	return data, ""
}

// ---------------------------------------------------------------------------
// Date grouping (03-07 Task 1): bounded head reads + EXIF DateTimeOriginal.
// ---------------------------------------------------------------------------

MP4_HEAD_CAP :: 2 * 1024 * 1024 // PANA lives in moov/udta before mdat
JPG_HEAD_CAP :: 256 * 1024      // camera JPEG APP1 is within the first 256 KiB

// read_head — reads AT MOST `cap` bytes of path into a fresh buffer (the
// bounded-read replacement for whole-file reads on the scan path: the APP1
// we care about sits near the head of both container shapes). Returns the
// bytes actually read (≤ cap) and "" on success; the buffer is the caller's
// to delete.
read_head :: proc(path: string, cap: int) -> ([]u8, string) {
	f, oerr := os.open(path)
	if oerr != nil do return nil, fmt.aprintf("exif: cannot open %s", path)
	defer os.close(f)
	data := make([]u8, cap)
	n, rerr := os.read(f, data)
	if rerr != nil do return nil, fmt.aprintf("exif: cannot read %s", path)
	return data[:n], ""
}

// TIFF IFD entry types referenced by the date walk.
TIFF_TYPE_ASCII :: 2
TIFF_TYPE_LONG  :: 4

// EXIF tags walked for the capture date.
TAG_EXIF_SUBIFD       :: 0x8769 // ExifSubIFD offset (LONG) in IFD0
TAG_DATETIME_ORIGINAL :: 0x9003 // DateTimeOriginal ASCII in the SubIFD

// parse_datetime_original — walk the TIFF block inside a lifted APP1:
//   byte order ("II" little / "MM" big, from the first 2 bytes)
//   → IFD0 entries → tag 0x8769 (ExifSubIFD offset, LONG)
//   → SubIFD entries → tag 0x9003 (DateTimeOriginal, ASCII
//     "YYYY:MM:DD HH:MM:SS\0")
// Returns "YYYY-MM-DD" (context-allocated) or nil when any step is
// missing/malformed. Bounds-check every offset against the APP1 length —
// never trust the file.
parse_datetime_original :: proc(app1: []u8) -> Maybe(string) {
	// app1 = FFE1 ++ len16 ++ "Exif\0\0" ++ TIFF header; the marker and
	// segment length occupy [0,4), the "Exif\0\0" magic [4,10), so the TIFF
	// base is app1[10:], and every IFD offset inside is relative to it.
	if len(app1) < 10+8 do return nil
	tiff := 10
	little := false
	if app1[tiff] == 'I' && app1[tiff+1] == 'I' {
		little = true
	} else if app1[tiff] == 'M' && app1[tiff+1] == 'M' {
		little = false
	} else {
		return nil // unknown byte order
	}
	if ifd_u16(app1, tiff+2, little) != 42 { return nil } // TIFF magic 0x2a
	ifd0_off := int(ifd_u32(app1, tiff+4, little))
	ifd0 := tiff + ifd0_off
	if ifd0 < tiff || ifd0+2 > len(app1) { return nil }

	// IFD0 → tag 0x8769 (ExifSubIFD offset, LONG, count 1 — value is inline).
	sub_entry, sub_val, sub_cnt, sub_typ, sub_ok := ifd_find(app1, ifd0, TAG_EXIF_SUBIFD, little)
	_ = sub_entry
	if !sub_ok || sub_typ != TIFF_TYPE_LONG || sub_cnt != 1 { return nil }
	sub_ifd := tiff + int(sub_val)
	if sub_ifd < tiff || sub_ifd+2 > len(app1) { return nil }

	// SubIFD → tag 0x9003 (DateTimeOriginal, ASCII "YYYY:MM:DD HH:MM:SS\0").
	dt_entry, dt_val, dt_cnt, dt_typ, dt_ok := ifd_find(app1, sub_ifd, TAG_DATETIME_ORIGINAL, little)
	if !dt_ok || dt_typ != TIFF_TYPE_ASCII { return nil }
	if dt_cnt < 11 { return nil } // need "YYYY-MM-DD" + NUL at minimum
	// ASCII values ≤ 4 bytes ride inline in the entry's value field; longer
	// values sit at tiff-relative offset dt_val.
	data_off := tiff + int(dt_val)
	if dt_cnt <= 4 { data_off = dt_entry + 8 }
	if data_off+10 > len(app1) { return nil }
	// Validate the shape: digits + ':' separators at the EXIF positions.
	for i := 0; i < 10; i += 1 {
		b := app1[data_off+i]
		if i == 4 || i == 7 {
			if b != ':' { return nil }
		} else if b < '0' || b > '9' {
			return nil
		}
	}
	out: [10]u8
	for i := 0; i < 4; i += 1 { out[i] = app1[data_off+i] }
	out[4] = '-'
	out[5] = app1[data_off+5]
	out[6] = app1[data_off+6]
	out[7] = '-'
	out[8] = app1[data_off+8]
	out[9] = app1[data_off+9]
	return strings.clone(string(out[:]), context.allocator)
}

// ---------------------------------------------------------------------------
// Internals: box walk and byte helpers (all big-endian, per ISO BMFF).
// ---------------------------------------------------------------------------

// TIFF-field byte-order readers: `little` selects little-endian ("II"),
// big-endian ("MM") otherwise.
ifd_u16 :: proc(d: []u8, off: int, little: bool) -> u32 {
	if little { return u32(d[off]) | u32(d[off+1]) << 8 }
	return u32(d[off]) << 8 | u32(d[off+1])
}

ifd_u32 :: proc(d: []u8, off: int, little: bool) -> u32 {
	if little {
		return u32(d[off]) | u32(d[off+1]) << 8 | u32(d[off+2]) << 16 | u32(d[off+3]) << 24
	}
	return be_u32(d, off)
}

// Walks ONE IFD at ifd_off (absolute index into d), returning the first
// entry with tag `tag`: (entry_off, raw value-field u32, count, type).
// Malformed/truncated IFDs bail with found=false — offsets are never
// trusted beyond len(d).
ifd_find :: proc(d: []u8, ifd_off: int, tag: u16, little: bool) -> (entry_off: int, val: u32, cnt: u32, typ: u16, found: bool) {
	if ifd_off < 0 || ifd_off+2 > len(d) { return }
	n := int(ifd_u16(d, ifd_off, little))
	base := ifd_off + 2
	for i := 0; i < n; i += 1 {
		e := base + i*12
		if e+12 > len(d) { return } // truncated IFD — stop, never overrun
		if u16(ifd_u16(d, e, little)) == tag {
			return e, ifd_u32(d, e+8, little), ifd_u32(d, e+4, little), u16(ifd_u16(d, e+2, little)), true
		}
	}
	return
}

// Walks ONE level of boxes in d[start:end), returning the payload range
// [bs, be) of the first box whose type is `typ`. A box's `size` is the
// total box size including its header; size==1 → 64-bit largesize follows
// the type; size==0 → the box extends to the end of the parent range.
find_box :: proc(d: []u8, start, end: int, typ: u32) -> (bs, be: int, found: bool) {
	off := start
	for off+8 <= end {
		size := int(be_u32(d, off))
		this_typ := be_u32(d, off+4)
		hdr := 8
		if size == 1 {
			if off+16 > end do break
			l := be_u64(d, off+8)
			if l > u64(end-off) do l = u64(end - off) // defensive: clamp to parent
			size = int(l)
			hdr = 16
		} else if size == 0 {
			size = end - off
		}
		if size < hdr || off+size > end do break // malformed / truncated
		if this_typ == typ do return off + hdr, off + size, true
		off += size
	}
	return
}

// First index >= from where d[i]==b0 && d[i+1]==b1; -1 when absent.
find_pair :: proc(d: []u8, from: int, b0, b1: u8) -> int {
	i := from
	for i+2 <= len(d) {
		if d[i] == b0 && d[i+1] == b1 do return i
		i += 1
	}
	return -1
}

be_u16 :: proc(d: []u8, off: int) -> u16 {
	return u16(d[off]) << 8 | u16(d[off+1])
}

be_u32 :: proc(d: []u8, off: int) -> u32 {
	return u32(d[off]) << 24 | u32(d[off+1]) << 16 | u32(d[off+2]) << 8 | u32(d[off+3])
}

be_u64 :: proc(d: []u8, off: int) -> u64 {
	v := u64(0)
	for k in 0..<8 {
		v = v << 8 | u64(d[off+k])
	}
	return v
}