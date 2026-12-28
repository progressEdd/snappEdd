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
// Internals: box walk and byte helpers (all big-endian, per ISO BMFF).
// ---------------------------------------------------------------------------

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