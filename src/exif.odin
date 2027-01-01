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
import "core:sync"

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

// ---------------------------------------------------------------------------
// Date walk (03-07): EXIF DateTimeOriginal out of a lifted APP1 segment.
// ---------------------------------------------------------------------------

// parse_datetime_original — walk the TIFF block inside a lifted APP1:
//   byte order ("II" little / "MM" big, from the first 2 bytes)
//   → IFD0 entries → tag 0x8769 (ExifSubIFD offset, LONG)
//   → SubIFD entries → tag 0x9003 (DateTimeOriginal, ASCII
//     "YYYY:MM:DD HH:MM:SS\0")
// Returns "YYYY-MM-DD" or nil when any step is missing/malformed. Bounds-
// check every offset against the APP1 length — never trust the file.
parse_datetime_original :: proc(app1: []u8) -> Maybe(string) {
	// Skip the JPEG APP1 wrapper to reach the TIFF header: FFE1 marker +
	// 2-byte segment length (counts itself), then "Exif\0\0". Accept a bare
	// TIFF (no wrapper) too — the walk only depends on the header.
	p := 0
	if len(app1) >= 4 && app1[0] == 0xff && app1[1] == 0xe1 {
		p = 4
	}
	if len(app1) >= p+6 && app1[p] == 'E' && app1[p+1] == 'x' && app1[p+2] == 'i' &&
		app1[p+3] == 'f' && app1[p+4] == 0 && app1[p+5] == 0 {
		p += 6
	}
	if p < 0 || p+8 > len(app1) { return nil }
	t := app1[p:] // every offset below is TIFF-relative; the slice bounds
	              // enforce "never past the APP1 buffer"
	le := false
	if t[0] == 'I' && t[1] == 'I' {
		le = true
	} else if t[0] == 'M' && t[1] == 'M' {
		le = false
	} else {
		return nil
	}

	// IFD0 starts at the u32 offset stored at TIFF+4.
	ifd0 := tiff_u32(t, 4, le)
	if ifd0 < 0 { return nil }

	// IFD0 → tag 0x8769 (ExifSubIFD pointer, type LONG(4), count 1).
	sub_typ, sub_cnt, sub_val, _, found := ifd_find_tag(t, ifd0, le, TAG_EXIF_SUBIFD)
	if !found || sub_typ != TIFF_TYPE_LONG || sub_cnt != 1 { return nil }

	// SubIFD → tag 0x9003 (DateTimeOriginal, type ASCII(2)).
	sub_ifd := sub_val
	if sub_ifd < 0 { return nil }
	dt_typ, dt_cnt, dt_val, dt_entry, found2 := ifd_find_tag(t, sub_ifd, le, TAG_DATETIME_ORIGINAL)
	if !found2 || dt_typ != TIFF_TYPE_ASCII || dt_cnt < 1 { return nil }

	// Resolve the ASCII value: count ≤ 4 lives inline in the 4-byte field
	// (entry+8), otherwise dt_val is a TIFF-relative offset.
	soff := dt_val
	inline := dt_cnt <= 4
	if inline { soff = dt_entry + 8 }
	if soff < 0 || soff+dt_cnt > len(t) { return nil }
	d := t[soff : soff+dt_cnt]

	// Validate "YYYY:MM:DD HH:MM:SS" (first 19 chars; the 20th is the NUL):
	// ':' at the date separators (4, 7) and time separators (13, 16), ' ' at
	// 10, digits everywhere else.
	if dt_cnt < 19 { return nil }
	for i := 0; i < 19; i += 1 {
		if i == 4 || i == 7 || i == 13 || i == 16 {
			if d[i] != ':' { return nil }
		} else if i == 10 {
			if d[i] != ' ' { return nil }
		} else if !(d[i] >= '0' && d[i] <= '9') {
			return nil
		}
	}
	// "YYYY-MM-DD" — fmt copies the date slices into a fresh string.
	return fmt.aprintf("%s-%s-%s", string(d[0:4]), string(d[5:7]), string(d[8:10]))
}

// TIFF IFD tags walked by parse_datetime_original / parse_exif_orientation.
TAG_EXIF_SUBIFD       :: 0x8769 // ExifSubIFD pointer (IFD0 → SubIFD)
TAG_DATETIME_ORIGINAL :: 0x9003 // DateTimeOriginal "YYYY:MM:DD HH:MM:SS\0"
TAG_ORIENTATION     :: 0x0112 // Orientation (IFD0, SHORT count-1)

// TIFF field types (the two the date walk cares about, plus SHORT for the
// Orientation walk — 04-06).
TIFF_TYPE_ASCII :: 2
TIFF_TYPE_LONG  :: 4
TIFF_TYPE_SHORT     :: 3      // 16-bit unsigned (the date walk never needed it)

// Endian-aware TIFF field readers; -1 signals an out-of-bounds offset.
tiff_u16 :: proc(t: []u8, off: int, le: bool) -> int {
	if off < 0 || off+2 > len(t) { return -1 }
	if le { return int(u16(t[off]) | u16(t[off+1]) << 8) }
	return int(u16(t[off]) << 8 | u16(t[off+1]))
}

tiff_u32 :: proc(t: []u8, off: int, le: bool) -> int {
	if off < 0 || off+4 > len(t) { return -1 }
	if le {
		return int(u32(t[off]) | u32(t[off+1]) << 8 | u32(t[off+2]) << 16 | u32(t[off+3]) << 24)
	}
	return int(u32(t[off]) << 24 | u32(t[off+1]) << 16 | u32(t[off+2]) << 8 | u32(t[off+3]))
}

// ifd_find_tag walks the IFD at t+ifd and returns the entry for `tag`:
// field type, count, raw 4-byte value (inline value or offset), and the
// entry's offset (for inline-field resolution). found=false when the IFD is
// malformed or the tag is absent.
ifd_find_tag :: proc(t: []u8, ifd: int, le: bool, tag: u16) -> (typ: u16, count, value, entry_off: int, found: bool) {
	n := tiff_u16(t, ifd, le)
	if n <= 0 { return }
	for i := 0; i < n; i += 1 {
		e := ifd + 2 + i*12
		if e+12 > len(t) { break } // malformed / truncated — stop walking
		tg := tiff_u16(t, e, le)
		if tg < 0 { break }
		if u16(tg) == tag {
			return u16(tiff_u16(t, e+2, le)), tiff_u32(t, e+4, le), tiff_u32(t, e+8, le), e, true
		}
	}
	return
}

// ---------------------------------------------------------------------------
// EXIF Orientation (04-06): tag 0x0112 out of a lifted APP1 segment — the
// upright-display fact the gallery thumb path needs for gallery↔scrub parity.
// ---------------------------------------------------------------------------

// parse_exif_orientation — Orientation (0x0112, SHORT count-1) from a lifted
// APP1 segment (same input shape as parse_datetime_original: FFE1 wrapper
// optional, "Exif\0\0" optional). Returns 1–8; 0 when absent/malformed.
parse_exif_orientation :: proc(app1: []u8) -> i32 {
	// Same wrapper skip as parse_datetime_original: FFE1 + 2-byte length,
	// then "Exif\0\0"; a bare TIFF is accepted too.
	p := 0
	if len(app1) >= 4 && app1[0] == 0xff && app1[1] == 0xe1 { p = 4 }
	if len(app1) >= p+6 && app1[p] == 'E' && app1[p+1] == 'x' && app1[p+2] == 'i' &&
		app1[p+3] == 'f' && app1[p+4] == 0 && app1[p+5] == 0 {
		p += 6
	}
	if p < 0 || p+8 > len(app1) { return 0 }
	t := app1[p:]
	le := false
	if t[0] == 'I' && t[1] == 'I' {
		le = true
	} else if t[0] == 'M' && t[1] == 'M' {
		le = false
	} else {
		return 0
	}
	ifd0 := tiff_u32(t, 4, le)
	if ifd0 < 0 { return 0 }
	typ, cnt, _, entry_off, found := ifd_find_tag(t, ifd0, le, TAG_ORIENTATION)
	if found && typ == TIFF_TYPE_SHORT && cnt == 1 {
		// SHORT count-1: the value is the first u16 of the entry's 4-byte
		// field (entry_off+8) — not the u32 ifd_find_tag returns.
		v := tiff_u16(t, entry_off+8, le)
		if v >= 1 && v <= 8 { return i32(v) }
	}
	return 0
}

// read_orientation — EXIF Orientation for path: the tag's value (1–8), or 1
// when the file carries no EXIF / no Orientation tag (callers treat "absent"
// and "upright" identically). Bounded head reads only — the gallery scan
// path must never whole-file-read (03-07 rule):
//   JPG: read_head(path, JPG_HEAD_CAP) → find_jpeg_app1 → parse.
//   MP4: read_head(path, MP4_HEAD_CAP) → find_pana_app1 → parse.
read_orientation :: proc(path: string, kind: MediaKind) -> i32 {
	switch kind {
	case .JPG:
		data, err := read_head(path, JPG_HEAD_CAP)
		if err != "" { return 1 }
		defer delete(data)
		if app1 := find_jpeg_app1(data); app1 != nil {
			if o := parse_exif_orientation(app1); o != 0 { return o }
		}
	case .MP4:
		data, err := read_head(path, MP4_HEAD_CAP)
		if err != "" { return 1 }
		defer delete(data)
		if app1 := find_pana_app1(data); app1 != nil {
			if o := parse_exif_orientation(app1); o != 0 { return o }
		}
	case .Other:
	}
	return 1
}

// orientation_cache — path → Orientation, session-lifetime (immutable per
// file, bounded by files-per-session, no eviction). The thumb worker reads
// this off the main thread — Odin maps are NOT thread-safe, so the cache is
// guarded by a mutex (04-06 Task 3 threading note).
orientation_cache: map[string]i32
orientation_cache_mutex: sync.Mutex

entry_orientation :: proc(path: string, kind: MediaKind) -> i32 {
	sync.mutex_lock(&orientation_cache_mutex)
	defer sync.mutex_unlock(&orientation_cache_mutex)
	if orientation_cache == nil { orientation_cache = make(map[string]i32) }
	if o, ok := orientation_cache[path]; ok { return o }
	o := read_orientation(path, kind)
	orientation_cache[path] = o
	return o
}

// ---------------------------------------------------------------------------
// Bounded head reads (03-07): the scan path never whole-file-reads.
// ---------------------------------------------------------------------------

MP4_HEAD_CAP :: 2 * 1024 * 1024 // PANA lives in moov/udta before mdat
JPG_HEAD_CAP :: 256 * 1024      // camera JPEG APP1 is within the first 256 KiB

// read_head returns at most `cap` leading bytes of path (fewer when the file
// is smaller). Same error style as read_whole_file.
read_head :: proc(path: string, cap: int) -> (data: []u8, err: string) {
	f, oerr := os.open(path)
	if oerr != nil { return nil, fmt.aprintf("exif: cannot open %s", path) }
	defer os.close(f)
	n, serr := os.file_size(f)
	if serr != nil { return nil, fmt.aprintf("exif: cannot size %s", path) }
	want := min(int(n), cap)
	data = make([]u8, want)
	got := 0
	for got < want {
		k, rerr := os.read(f, data[got:])
		if rerr != nil {
			delete(data)
			return nil, fmt.aprintf("exif: cannot read %s", path)
		}
		if k == 0 { break } // short file raced the size probe — fine
		got += k
	}
	return data[:got], ""
}

// Reads a whole file into memory. GF9 clips are a few MB; PANA ~131 KB.
// NOTE (03-07): the gallery scan path must NOT use this — it uses read_head
// (bounded) instead; this stays for the save/exifdump whole-file paths.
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