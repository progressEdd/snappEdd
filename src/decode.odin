package app

// Video decode layer over ffmpeg's C libraries (libavformat/libavcodec/
// libavutil/libswscale) — the single decode implementation shared by Linux
// and Android (01-06): the frame you preview is the frame you save.
//
// Settled corpus facts drive the design: GF9 clips are exactly 30 frames,
// h264 3504x2336, yuvj420p full range (pc), bt709 @ 29.97 fps. Strategy:
// decode the whole clip once into a cached downscaled preview strip;
// full-res single-frame decode on save.
//
// FFI notes:
//   - Struct declarations below are minimal (only fields we touch), with
//     field offsets verified against the installed ffmpeg headers via
//     offsetof (ffmpeg 9.1, x86_64) — see 01-02-SUMMARY.md.
//   - C array parameters (sws_scale's `uint8_t *dst[4]`) are declared as
//     pointers-to-array; Odin passes fixed arrays by value, which does not
//     match C's pointer decay (verified by spike).
//   - This Odin dev version spells boolean operators `||` / `&&` / `!`.
//   - Link flags: -lavformat -lavcodec -lswscale -lavutil (supplied by
//     build.sh; on NixOS the nix-shell wrapper provides the -L paths).
//
// Full-range is load-bearing (research verification pass): the source is
// yuvj420p / color_range=pc. We pass ctx->pix_fmt straight through to
// swscale so it sees the JPEG-range pixel format and converts full -> RGB
// via the standard bt709 full-range path. No flags forcing limited-range
// handling, no pre-conversion via yuv420p.

import "core:c"
import "core:fmt"
import "core:mem"
import "core:strings"

// ---------------------------------------------------------------------------
// Public API — the contract every later plan uses.
// ---------------------------------------------------------------------------

Frame :: struct {
	width, height: i32,
	rgb:           []u8, // width*height*3, row-major, top-down, RGB24
}

// Decode EVERY frame of clip_path, each scaled to `preview_width` px wide
// (height rounded to even), converted to RGB24. Clips are ~30 frames — the
// whole clip is the cache; no seeking, no partial decode.
decode_clip_preview :: proc(clip_path: string, preview_width: i32) -> ([]Frame, string) {
	sess, err := open_decode_session(clip_path)
	defer close_decode_session(&sess)
	if err != "" do return nil, err

	src_w, src_h := c.int(sess.ctx.width), c.int(sess.ctx.height)
	if src_w <= 0 || src_h <= 0 do return nil, "decode: non-positive source dimensions"
	// Scaled height matching ffmpeg scale=W:-2: truncate, then round up to
	// even (chroma-friendly). For 3504x2336 -> 640 wide this yields 426.
	ph := (src_h*c.int(preview_width)) / src_w
	if ph % 2 != 0 do ph += 1
	if ph < 2 do ph = 2 // degenerate tiny widths (e.g. a 1px counting pass) still need a valid frame

	// swscale context is created lazily on the first decoded frame: the
	// source pixel format is NONE (-1) in the container params and only
	// becomes known (yuvj420p) once the decoder reads the bitstream.
	sws: ^SwSContext = nil
	defer free_sws_if_set(sws)

	row_stride := c.int(preview_width) * 3
	dst_buf := make([]u8, int(row_stride*ph))
	defer delete(dst_buf)

	frames := make([dynamic]Frame, 0, 32) // clips are ~30 frames

	// Decode loop: read packets -> send -> receive -> scale -> own the RGB.
	eof := false
	for !eof {
		ret := av_read_frame(sess.fmt_ctx, sess.pkt)
		if ret < 0 {
			// AVERROR_EOF ends the clip; any other negative is fatal.
			if ret != AVERROR_EOF do return nil, fmt.aprintf("decode: av_read_frame failed: %d", ret)
			eof = true
		} else if sess.pkt.stream_index == sess.video_idx {
			sret := avcodec_send_packet(sess.ctx, sess.pkt)
			if sret < 0 && sret != AVERROR_EAGAIN do return nil, fmt.aprintf("decode: avcodec_send_packet failed: %d", sret)
			for {
				rret := avcodec_receive_frame(sess.ctx, sess.frame)
				if rret == 0 {
					if e := ensure_sws(&sws, &sess, c.int(preview_width), ph); e != "" do return nil, e
					scale_frame_to_rgb(sws, sess.frame, dst_buf, preview_width, i32(ph), row_stride, src_h)
					frame := Frame{
						width  = preview_width,
						height = i32(ph),
						rgb    = clone_u8(dst_buf[:]),
					}
					_, aerr := append(&frames, frame)
					if aerr != nil do return nil, "decode: frame allocation failed"
				} else if rret == AVERROR_EAGAIN || rret == AVERROR_EOF {
					break // need more packets, or decoder drained
				} else {
					return nil, fmt.aprintf("decode: avcodec_receive_frame failed: %d", rret)
				}
			}
		}
	}

	// Drain: flush buffered frames with a NULL packet.
	sret := avcodec_send_packet(sess.ctx, nil)
	if sret < 0 && sret != AVERROR_EAGAIN do return nil, fmt.aprintf("decode: flush send_packet failed: %d", sret)
	for {
		rret := avcodec_receive_frame(sess.ctx, sess.frame)
		if rret == 0 {
			if e := ensure_sws(&sws, &sess, c.int(preview_width), ph); e != "" do return nil, e
			scale_frame_to_rgb(sws, sess.frame, dst_buf, preview_width, i32(ph), row_stride, src_h)
			frame := Frame{
				width  = preview_width,
				height = i32(ph),
				rgb    = clone_u8(dst_buf[:]),
			}
			_, aerr := append(&frames, frame)
			if aerr != nil do return nil, "decode: frame allocation failed"
		} else if rret == AVERROR_EAGAIN || rret == AVERROR_EOF {
			break
		} else {
			return nil, fmt.aprintf("decode: drain receive_frame failed: %d", rret)
		}
	}

	return frames[:], ""
}

// Decode one frame at native resolution (3504x2336). For a 1 s clip,
// decoding from the start and discarding frames < index is correct and
// fast (<1 s).
decode_frame_full :: proc(clip_path: string, index: i32) -> (Frame, string) {
	sess, err := open_decode_session(clip_path)
	defer close_decode_session(&sess)
	if err != "" do return Frame{}, err

	src_w, src_h := c.int(sess.ctx.width), c.int(sess.ctx.height)
	if src_w <= 0 || src_h <= 0 do return Frame{}, "decode: non-positive source dimensions"

	// Native-resolution convert to RGB24 (identity geometry, full range).
	// swscale context created lazily on the first frame (see decode_clip_preview).
	sws: ^SwSContext = nil
	defer free_sws_if_set(sws)

	row_stride := src_w * 3
	dst_buf := make([]u8, int(row_stride*src_h))
	defer delete(dst_buf)

	count := i32(0)

	// Receive-loop helper: materialize the wanted frame, discard earlier ones.
	receive_one :: proc(
		sess: ^DecodeSession, sws_ref: ^^SwSContext, dst: []u8,
		row_stride: c.int, dst_w, dst_h: i32, count: ^i32, want: i32,
	) -> (Frame, bool, string) {
		for {
			rret := avcodec_receive_frame(sess.ctx, sess.frame)
			if rret == 0 {
				if e := ensure_sws(sws_ref, sess, c.int(dst_w), c.int(dst_h)); e != "" do return Frame{}, false, e
				if count^ == want {
					scale_frame_to_rgb(sws_ref^, sess.frame, dst, dst_w, dst_h, row_stride, c.int(dst_h))
					return Frame{
						width  = dst_w,
						height = dst_h,
						rgb    = clone_u8(dst[:]),
					}, true, ""
				}
				count^ += 1
			} else if rret == AVERROR_EAGAIN || rret == AVERROR_EOF {
				return Frame{}, false, ""
			} else {
				return Frame{}, false, fmt.aprintf("decode: avcodec_receive_frame failed: %d", rret)
			}
		}
	}

	eof := false
	for !eof {
		ret := av_read_frame(sess.fmt_ctx, sess.pkt)
		if ret < 0 {
			if ret != AVERROR_EOF do return Frame{}, fmt.aprintf("decode: av_read_frame failed: %d", ret)
			eof = true
		} else if sess.pkt.stream_index == sess.video_idx {
			sret := avcodec_send_packet(sess.ctx, sess.pkt)
			if sret < 0 && sret != AVERROR_EAGAIN do return Frame{}, fmt.aprintf("decode: avcodec_send_packet failed: %d", sret)
			frame, found, ferr := receive_one(&sess, &sws, dst_buf, row_stride, i32(src_w), i32(src_h), &count, index)
			if ferr != "" do return Frame{}, ferr
			if found do return frame, ""
		}
	}

	// Drain: flush buffered frames with a NULL packet.
	sret := avcodec_send_packet(sess.ctx, nil)
	if sret < 0 && sret != AVERROR_EAGAIN do return Frame{}, fmt.aprintf("decode: flush send_packet failed: %d", sret)
	frame, found, ferr := receive_one(&sess, &sws, dst_buf, row_stride, i32(src_w), i32(src_h), &count, index)
	if ferr != "" do return Frame{}, ferr
	if found do return frame, ""

	return Frame{}, fmt.aprintf("decode: frame index %d out of range (decoded %d frames)", index, count)
}

// Create the swscale context on first use. The source pixel format is only
// authoritative on a decoded frame (sess.frame.format): the container params
// report AV_PIX_FMT_NONE (-1) for h264 until the decoder reads the bitstream,
// and feeding -1 to sws_getContext trips an internal swscale assertion.
ensure_sws :: proc(sws_ref: ^^SwSContext, sess: ^DecodeSession, dst_w, dst_h: c.int) -> string {
	if sws_ref^ != nil do return ""
	src_w, src_h := c.int(sess.ctx.width), c.int(sess.ctx.height)
	sws_ref^ = sws_getContext(src_w, src_h, sess.frame.format, dst_w, dst_h, AV_PIX_FMT_RGB24, 0, nil, nil, nil)
	if sws_ref^ == nil do return "decode: sws_getContext failed"
	return ""
}

// Free a lazily-created swscale context at scope exit (nil-safe).
free_sws_if_set :: proc(p: ^SwSContext) {
	if p != nil do sws_freeContext(p)
}

// Own a copy of a buffer (the decode scratch buffers are reused per frame).
clone_u8 :: proc(src: []u8) -> []u8 {
	dst := make([]u8, len(src))
	copy(dst[:], src[:])
	return dst
}

// Scale one decoded frame into `dst` (dst_w*dst_h*3 bytes, row stride
// row_stride) via swscale, full-range preserved.
scale_frame_to_rgb :: proc(
	sws: ^SwSContext, src: ^AVFrame, dst: []u8,
	dst_w, dst_h: i32, row_stride: c.int, src_h: c.int,
) {
	src_planes: [4]^u8   = {nil, nil, nil, nil}
	src_stride: [4]c.int = {0, 0, 0, 0}
	dst_planes: [4]^u8   = {&dst[0], nil, nil, nil}
	dst_stride: [4]c.int = {row_stride, 0, 0, 0}
	copy(src_planes[:], src.data[:])
	copy(src_stride[:], src.linesize[:])
	got := sws_scale(sws, &src_planes, &src_stride, 0, src_h, &dst_planes, &dst_stride)
	assert(got >= 0, "sws_scale failed")
}

// ---------------------------------------------------------------------------
// Internals: FFI declarations and session lifecycle.
// ---------------------------------------------------------------------------

AVMEDIA_TYPE_VIDEO :: c.int(0)
AV_PIX_FMT_RGB24   :: c.int(2)
AVERROR_EOF        :: c.int(-541478725) // FFERRTAG('E','O','F',' ')
AVERROR_EAGAIN     :: c.int(-11)        // -EAGAIN (Linux errno 11)

foreign import libavformat "system:avformat"
foreign import libavcodec  "system:avcodec"
foreign import libavutil   "system:avutil"
foreign import libswscale  "system:swscale"

// Minimal struct declarations — only the fields we touch, at the offsets
// verified against the installed ffmpeg 9.1 headers (offsetof):
//   AVCodec.id = 20, AVStream.codecpar = 16, AVCodecParameters.codec_id = 4,
//   AVCodecContext.width = 112, AVCodecContext.pix_fmt = 136,
//   AVFrame.data = 0, AVFrame.linesize = 64, AVPacket.stream_index = 36.
AVFormatContext :: struct {} // opaque: pointer-handled only
SwSContext      :: struct {} // opaque: pointer-handled only

AVCodec :: struct {
	_pad: [20]u8,
	id:   c.int, // enum AVCodecID
}

AVCodecParameters :: struct {
	codec_type: c.int, // enum AVMediaType
	codec_id:   c.int, // enum AVCodecID
}

AVStream :: struct {
	_pad:     [16]u8,
	codecpar: ^AVCodecParameters,
}

AVCodecContext :: struct {
	_pad0:   [112]u8,
	width:   c.int,
	height:  c.int,
	_pad1:   [16]u8,
	pix_fmt: c.int, // enum AVPixelFormat
}

AVFrame :: struct {
	data:     [8]^u8,    // offset 0
	linesize: [8]c.int,  // offset 64
	_pad:     [20]u8,    // width (104) / height (108) live here; we don't read them
	format:   c.int,     // offset 116 — the frame's actual pixel format
}

AVPacket :: struct {
	_pad:         [36]u8,
	stream_index: c.int,
}

foreign libavformat {
	avformat_open_input  :: proc "c" (s: ^^AVFormatContext, filename: cstring, fmt: rawptr, opts: rawptr) -> c.int ---
	av_find_best_stream  :: proc "c" (ic: ^AVFormatContext, t: c.int, wanted_stream_nb: c.int, related_stream: c.int, decoder_ret: ^^AVCodec, flags: c.int) -> c.int ---
	av_read_frame        :: proc "c" (ic: ^AVFormatContext, pkt: ^AVPacket) -> c.int ---
	avformat_close_input :: proc "c" (s: ^^AVFormatContext) ---
}

foreign libavcodec {
	avcodec_find_decoder          :: proc "c" (id: c.int) -> ^AVCodec ---
	avcodec_alloc_context3        :: proc "c" (codec: ^AVCodec) -> ^AVCodecContext ---
	avcodec_parameters_to_context :: proc "c" (avctx: ^AVCodecContext, par: ^AVCodecParameters) -> c.int ---
	avcodec_open2                 :: proc "c" (avctx: ^AVCodecContext, codec: ^AVCodec, opts: rawptr) -> c.int ---
	avcodec_send_packet           :: proc "c" (avctx: ^AVCodecContext, avpkt: ^AVPacket) -> c.int ---
	avcodec_receive_frame         :: proc "c" (avctx: ^AVCodecContext, frame: ^AVFrame) -> c.int ---
	avcodec_free_context          :: proc "c" (avctx: ^^AVCodecContext) ---
	av_packet_alloc               :: proc "c" () -> ^AVPacket ---
	av_packet_free                :: proc "c" (pkt: ^^AVPacket) ---
}

foreign libavutil {
	av_frame_alloc :: proc "c" () -> ^AVFrame ---
	av_frame_free  :: proc "c" (frame: ^^AVFrame) ---
}

foreign libswscale {
	sws_getContext  :: proc "c" (src_w, src_h, src_format: c.int, dst_w, dst_h, dst_format: c.int, flags: c.int, src_src: rawptr, dst_src: rawptr, src_dst: rawptr) -> ^SwSContext ---
	sws_scale       :: proc "c" (sws: ^SwSContext, src_slice: ^[4]^u8, src_stride: ^[4]c.int, src_slice_y: c.int, src_slice_h: c.int, dst: ^[4]^u8, dst_stride: ^[4]c.int) -> c.int ---
	sws_freeContext :: proc "c" (c: ^SwSContext) ---
}

// One opened clip: format context, decoder context, stream, packet/frame
// scratch objects. Every exit path closes everything (close_decode_session).
DecodeSession :: struct {
	fmt_ctx:   ^AVFormatContext,
	ctx:       ^AVCodecContext,
	codec:     ^AVCodec,
	stream:    ^AVStream,
	pkt:       ^AVPacket,
	frame:     ^AVFrame,
	video_idx: i32,
}

open_decode_session :: proc(clip_path: string) -> (sess: DecodeSession, err: string) {
	c_path, cerr := strings.clone_to_cstring(clip_path)
	if cerr != nil do return sess, "decode: path allocation failed"
	defer mem.free(rawptr(c_path))

	ret := avformat_open_input(&sess.fmt_ctx, c_path, nil, nil)
	if ret < 0 do return sess, fmt.aprintf("decode: avformat_open_input failed: %d", ret)
	// On failure the API leaves *ps NULL; close_decode_session guards nils.

	dec_codec: ^AVCodec = nil
	video_idx := av_find_best_stream(sess.fmt_ctx, AVMEDIA_TYPE_VIDEO, -1, -1, &dec_codec, 0)
	if video_idx < 0 do return sess, fmt.aprintf("decode: av_find_best_stream failed: %d", video_idx)
	sess.video_idx = video_idx

	// fmt->streams (offset 48) is an AVStream**; the array lives on the
	// heap, so walk: field -> array base -> element video_idx.
	field_addr := uintptr(rawptr(sess.fmt_ctx)) + 48
	array_base := ((^^AVStream)(field_addr))^           // fmt->streams: head of the heap array
	elem := (^^AVStream)(uintptr(array_base) + uintptr(video_idx)*size_of(^AVStream))
	sess.stream = elem^
	if sess.stream == nil do return sess, "decode: null stream pointer"

	sess.codec = avcodec_find_decoder(sess.stream.codecpar.codec_id)
	if sess.codec == nil do return sess, "decode: no decoder found for stream codec id"

	sess.ctx = avcodec_alloc_context3(sess.codec)
	if sess.ctx == nil do return sess, "decode: avcodec_alloc_context3 failed"
	if avcodec_parameters_to_context(sess.ctx, sess.stream.codecpar) < 0 do return sess, "decode: avcodec_parameters_to_context failed"
	if avcodec_open2(sess.ctx, sess.codec, nil) < 0 do return sess, "decode: avcodec_open2 failed"

	sess.pkt = av_packet_alloc()
	if sess.pkt == nil do return sess, "decode: av_packet_alloc failed"
	sess.frame = av_frame_alloc()
	if sess.frame == nil do return sess, "decode: av_frame_alloc failed"

	return sess, ""
}

close_decode_session :: proc(sess: ^DecodeSession) {
	if sess.frame != nil   do av_frame_free(&sess.frame)
	if sess.pkt != nil     do av_packet_free(&sess.pkt)
	if sess.ctx != nil     do avcodec_free_context(&sess.ctx)
	if sess.fmt_ctx != nil do avformat_close_input(&sess.fmt_ctx)
	sess^ = DecodeSession{}
}