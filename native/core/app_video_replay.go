package core

import (
	"context"
	"encoding/binary"
	"errors"
	"fmt"
	"io"
	"net/http"
	"time"
)

func (r *playbackRecord) startAvailable(ctx context.Context, cache *videoCache) bool {
	v, ok := cache.lookup(r.gen, r.key)
	if !ok || !v.sameVersion(r.version) {
		return false
	}
	var data []byte
	var base int64
	read := func(pos, length int64, dst []byte) bool {
		for length > 0 {
			if ctx.Err() != nil {
				return false
			}
			if pos < base || pos-base >= int64(len(data)) {
				data, _ = cache.read(r.gen, r.key, v, pos)
				base = pos
				if len(data) == 0 {
					return false
				}
			}
			n := min(length, int64(len(data))-(pos-base))
			if dst != nil {
				dst = dst[copy(dst, data[pos-base:pos-base+n]):]
			}
			length -= n
			pos += n
		}
		return true
	}
	if len(r.choice.media[0].CENCKey) != 0 && !read(0, min(v.Total, 1<<20), nil) {
		return false
	}
	var header [16]byte
	if !read(0, min(v.Total, 8), header[:]) {
		return false
	}
	if string(header[4:8]) != "ftyp" {
		return true
	}
	var pos int64
	var metadata, samples bool
	for range 64 {
		if pos > v.Total-8 || !read(pos, 8, header[:]) {
			return false
		}
		size, head := int64(binary.BigEndian.Uint32(header[:])), int64(8)
		if size == 1 {
			if !read(pos+8, 8, header[8:]) {
				return false
			}
			size, head = int64(binary.BigEndian.Uint64(header[8:])), 16
		} else if size == 0 {
			size = v.Total - pos
		}
		if size < head || size > v.Total-pos {
			return false
		}
		switch string(header[4:8]) {
		case "moov":
			metadata = size <= 64<<20 && read(pos, size, nil)
		case "mdat":
			samples = size > head && read(pos+head, 1, nil)
		case "ftyp":
			if size > 1<<20 || !read(pos, size, nil) {
				return false
			}
		}
		if metadata && samples {
			return true
		}
		pos += size
	}
	return false
}

func (s *videoSession) replayResponse(stream *nativeStreamServer, req *http.Request) (*http.Response, error) {
	r := s.replay
	if !r.valid(stream.downloader, s.cache) {
		return nil, ErrSourceUnavailable
	}
	v := r.version
	start, end, valid := cencRequestRange(req.Header.Get("Range"), v.Total)
	if !valid {
		h := make(http.Header)
		h.Set("Content-Range", fmt.Sprintf("bytes */%d", v.Total))
		return &http.Response{Request: req, StatusCode: http.StatusRequestedRangeNotSatisfiable, Header: h, Body: http.NoBody}, nil
	}
	if cond := req.Header.Get("If-Range"); cond != "" && cond != v.ETag {
		return nil, errVideoChanged
	}
	if current, ok := s.cache.lookup(r.gen, r.key); ok && !current.sameVersion(v) {
		return nil, errVideoChanged
	}
	if req.Method == http.MethodHead {
		return videoResponse(req, v, start, end, http.NoBody), nil
	}
	if first, _, missing := s.cache.gap(r.gen, r.key, v, start, end); missing && first == start && len(r.choice.media[0].CENCKey) == 0 {
		return nil, errPlaybackNetwork
	}
	f := &videoFetch{stream: stream, state: s, request: req, key: r.key}
	body := &videoRangeBody{fetch: f, version: v, pos: start, end: end}
	return videoResponse(req, v, start, end, body), nil
}

type playbackRead struct {
	io.ReadCloser
	ctx   context.Context
	state *videoSession
}

func (b *playbackRead) Read(p []byte) (int, error) {
	n, err := b.ReadCloser.Read(p)
	if errors.Is(err, io.ErrUnexpectedEOF) {
		b.state.noteRead(b.ctx, errPlaybackNetwork)
	} else if n > 0 || err != nil {
		b.state.noteRead(b.ctx, err)
	}
	return n, err
}

func (s *videoSession) noteRead(ctx context.Context, err error) {
	if ctx.Err() != nil || errors.Is(err, context.Canceled) {
		return
	}
	var until int64
	if playbackNetworkError(err) {
		until = time.Now().Add(2 * time.Minute).UnixMilli()
	}
	s.blockedUntil.Store(until)
}
