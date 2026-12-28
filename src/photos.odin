package app

// Folder model (01-04 Task 1): scan a folder, classify every media file as a
// still (JPG) or a clip (MP4), and count them. The gallery grid, the status
// bar, and the scrub view all read this model — one folder in, sorted entries
// out. No recursion, no writes: the camera's JPGs are display-only.
//
// Settled corpus facts (01-CONTEXT): the sample folder holds 1228 files —
// 617 MP4 + 611 JPG, `P<NNNNNNN>` numbering independent per type — so a scan
// of it must yield exactly 611 images / 617 videos (machine-checked by the
// task-1 scratch harness).

import "core:fmt"
import "core:os"
import "core:strings"

MediaKind :: enum { JPG, MP4, Other }

Entry :: struct {
	name, path: string,
	kind:       MediaKind,
	size:       int,
}

// counts returns the still/clip tallies for the status bar's
// "N images, M videos" line.
counts :: proc(entries: []Entry) -> (images, videos: int) {
	for e in entries {
		switch e.kind {
		case .JPG:
			images += 1
		case .MP4:
			videos += 1
		case .Other:
			// Excluded at scan time; belt-and-braces here.
		}
	}
	return
}

// scan_folder lists dir (no recursion), keeps only JPG + MP4 regular files
// (Other excluded), and returns the entries sorted by name — so
// P1020803.MP4 and P1020803_f0042.JPG sit near each other. Returns a
// non-empty error string when the folder cannot be read; the caller keeps
// the app running on a bad path (Task 4).
scan_folder :: proc(dir: string) -> ([]Entry, string) {
	fis, err := os.read_directory_by_path(dir, -1, context.allocator)
	if err != nil {
		return nil, fmt.aprintf("scan: cannot read folder: %v", err)
	}

	entries := make([dynamic]Entry, 0, len(fis))
	for fi in fis {
		if fi.type != .Regular { continue }
		kind := ext_kind(fi.name)
		if kind == .Other { continue }
		joined, jerr := os.join_path([]string{dir, fi.name}, context.allocator)
		if jerr != nil {
			os.file_info_slice_delete(fis, context.allocator)
			delete(entries)
			return nil, "scan: path allocation failed"
		}
		name := strings.clone(fi.name, context.allocator)
		_, aerr := append(&entries, Entry{name = name, path = joined, kind = kind, size = int(fi.size)})
		if aerr != nil {
			delete(joined)
			delete(name)
			os.file_info_slice_delete(fis, context.allocator)
			delete(entries)
			return nil, "scan: entry allocation failed"
		}
	}
	os.file_info_slice_delete(fis, context.allocator)

	sort_entries_by_name(entries[:])
	return entries[:], ""
}

// ext_kind classifies by file extension, case-insensitively:
// .jpg/.jpeg/.JPG → JPG, .mp4/.MP4 → MP4, everything else → Other.
ext_kind :: proc(name: string) -> MediaKind {
	n := len(name)
	if n >= 4 {
		suffix := name[n-4:]
		if eq_ignore_case(suffix, ".mp4") { return .MP4 }
		if eq_ignore_case(suffix, ".jpg")  { return .JPG }
	}
	if n >= 5 && eq_ignore_case(name[n-5:], ".jpeg") { return .JPG }
	return .Other
}

eq_ignore_case :: proc(a, b: string) -> bool {
	if len(a) != len(b) { return false }
	for i := 0; i < len(a); i += 1 {
		if lower_ascii(a[i]) != lower_ascii(b[i]) { return false }
	}
	return true
}

lower_ascii :: proc(c: u8) -> u8 {
	if c >= 'A' && c <= 'Z' { return c + 32 }
	return c
}

// sort_entries_by_name — insertion sort by byte order (n ≈ 1228, one-shot;
// stable and dependency-free). Plain lexicographic order is what puts the
// MP4 and its camera-extracted JPG neighbours together.
sort_entries_by_name :: proc(entries: []Entry) {
	for i := 1; i < len(entries); i += 1 {
		j := i
		for j > 0 && strings.compare(entries[j-1].name, entries[j].name) > 0 {
			entries[j], entries[j-1] = entries[j-1], entries[j]
			j -= 1
		}
	}
}