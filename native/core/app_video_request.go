package core

import (
	"bytes"
	"crypto/sha256"
	"errors"
	"fmt"
	"io"
	"mime"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"
)

func videoEpisode(task Task) string {
	if task.Chapter.ID == "" {
		return ""
	}
	return task.DramaID + "\x00" + task.Chapter.ID
}

type videoSession struct {
	candidate       *playbackRecord
	replay          *playbackRecord
	trackPlayback   bool
	blockedUntil    atomic.Int64
	cache           *videoCache
	gen             uint64
	scope           string
	hasEpisode      bool
	fileVersion     videoVersion
	fileConflict    bool
	mu              sync.Mutex
	verified        map[string]videoVersion
	skip            string
	localRange      *videoSessionRange
	rangeEpoch      uint64
	disk, network   atomic.Int64
	written, memory atomic.Int64
}

func (s *videoSession) init(stream *nativeStreamServer, session *nativeStreamSession, episode string, media ProviderMedia) {
	cache := stream.videoCache
	if cache == nil || session.credentials != nil || stream.downloader.isIncognito(session.source) {
		return
	}
	s.gen = cache.generation()
	if s.gen == 0 {
		return
	}
	s.cache = cache
	s.hasEpisode = episode != ""
	s.scope = fmt.Sprintf("%q:%q:%d:%q", session.source, episode, media.Quality, session.referer)
	if session.source == "hongguo" && s.hasEpisode && media.FileSize > 0 && validVideoFileHash(media.FileHash) {
		s.fileVersion = videoVersion{FileHash: media.FileHash, Total: media.FileSize}
	}
	s.verified = make(map[string]videoVersion)
}

func (s *videoSession) report(stream *nativeStreamServer, session *nativeStreamSession) {
	if s.cache == nil || stream.downloader.diagnostics == nil || s.gen != s.cache.generation() {
		return
	}
	s.mu.Lock()
	skip := s.skip
	s.mu.Unlock()
	stream.downloader.recordDiagnostic(diagnosticEvent{Event: "stream.video_cache", Level: "info", Source: session.source, Message: fmt.Sprintf("trace=%s disk_bytes=%d upstream_bytes=%d written_bytes=%d memory_bytes=%d skip=%s", session.diagnosticID, s.disk.Load(), s.network.Load(), s.written.Load(), s.memory.Load(), skip)})
}

func (s *videoSession) skipped(reason string) {
	s.rejectReplay()
	s.mu.Lock()
	s.skip = reason
	s.mu.Unlock()
}

func (s *videoSession) remember(key string, version videoVersion, pin bool) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if version.FileHash != "" && s.fileConflict {
		return false
	}
	if old, ok := s.verified[key]; pin && ok && !old.sameVersion(version) {
		return false
	}
	s.verified[key] = version
	if s.candidate != nil && (s.candidate.key != key || !s.candidate.version.sameVersion(version)) {
		s.candidate.key, s.candidate.version = key, version
		r := *s.candidate
		r.choice.scope.save(&r)
	}
	return true
}

type videoFetch struct {
	stream  *nativeStreamServer
	state   *videoSession
	request *http.Request
	asset   nativeStreamAsset
	key     string
	pin     bool
	hongguo bool
}

func (stream *nativeStreamServer) videoRequest(session *nativeStreamSession, asset nativeStreamAsset, request *http.Request) (*http.Response, error) {
	s := &session.video
	var resp *http.Response
	var err error
	if s.replay != nil {
		resp, err = s.replayResponse(stream, request)
	} else {
		resp, err = stream.onlineVideoRequest(session, asset, request)
	}
	if !s.trackPlayback || asset.kind != "media" {
		return resp, err
	}
	if errors.Is(err, errVideoChanged) || resp != nil && (resp.StatusCode == 401 || resp.StatusCode == 403 || resp.StatusCode == 410 || resp.StatusCode == 429) {
		s.rejectReplay()
	}
	ctx := request.Context()
	if ctx.Value(nativeStreamDiagnosticKey{}) != nil {
		if err != nil || resp.StatusCode >= 400 {
			s.noteRead(ctx, err)
		} else if request.Method == http.MethodGet {
			resp.Body = &playbackRead{ReadCloser: resp.Body, ctx: ctx, state: s}
		}
	}
	return resp, err
}

func (stream *nativeStreamServer) onlineVideoRequest(session *nativeStreamSession, asset nativeStreamAsset, request *http.Request) (*http.Response, error) {
	s := &session.video
	media := asset.kind == "media"
	segment := asset.vod && (asset.kind == "segment" || asset.kind == "map")
	if s.cache == nil || (!media && !segment) || request.Method != http.MethodGet || strings.Contains(request.Header.Get("Range"), ",") || s.gen != s.cache.generation() || stream.downloader.isIncognito(session.source) {
		return stream.nativeRequest(request)
	}
	if request.URL.User != nil || stream.downloader.mediaAuthorizer(request.URL) != nil {
		s.skipped("credentials")
		return stream.nativeRequest(request)
	}
	hongguo := media && session.source == "hongguo" && s.hasEpisode
	f := videoFetch{stream: stream, state: s, request: request, asset: asset, pin: media && len(session.cencKey) > 0, hongguo: hongguo}
	address := request.URL.String()
	if hongguo && s.fileVersion.FileHash != "" {
		s.mu.Lock()
		conflict := s.fileConflict
		s.mu.Unlock()
		if conflict || request.Header.Get("If-Range") != "" {
			return f.upstream(request)
		}
		address = fmt.Sprintf("file:%t:%s:%d", f.pin, s.fileVersion.FileHash, s.fileVersion.Total)
	} else if hongguo {
		query := request.URL.Query()
		for name := range query {
			switch strings.ToLower(name) {
			case "sign", "signature", "expires", "expire", "nonce", "t", "ts", "x-signature", "x-expires",
				"btag", "cdn_type", "req_cdn_type", "dy_q", "ft", "l", "n80_tk", "pdp":
				query.Del(name)
			}
		}
		address = fmt.Sprintf("variant:%t:%s", len(session.cencKey) > 0, query.Encode())
	}
	key := fmt.Sprintf("%x", sha256.Sum256([]byte(fmt.Sprintf("%s:%s:%q:%q", s.scope, asset.kind, asset.transform, address))))
	f.key = key
	if hongguo && s.fileVersion.FileHash == "" {
		s.mu.Lock()
		local := s.localRange
		s.mu.Unlock()
		if local != nil && local.address == request.URL.String() && time.Now().Before(local.until) {
			if resp := local.response(request, s); resp != nil {
				return resp, nil
			}
			return f.cold()
		}
	}
	version, ok := s.cache.lookup(s.gen, key)
	if !ok || version.FileHash != "" && (!hongguo || !version.sameVersion(s.fileVersion)) {
		return f.cold()
	}
	start, end, valid := cencRequestRange(request.Header.Get("Range"), version.Total)
	if cond := request.Header.Get("If-Range"); !valid || (cond != "" && cond != version.ETag) {
		return f.cold()
	}
	first, last, missing := s.cache.gap(s.gen, key, version, start, end)
	if missing && first == start && last == end {
		return f.cold()
	}
	s.mu.Lock()
	verified := s.verified[key].sameVersion(version)
	s.mu.Unlock()
	body := &videoRangeBody{fetch: &f, version: version, pos: start, end: end}
	if !verified || missing && first == start {
		conditional := !missing && segment && request.Header.Get("Range") == ""
		if !missing {
			first, last = start, start
		}
		resp, err := f.probe(first, last, version, conditional)
		if err != nil {
			return nil, err
		}
		if resp.StatusCode >= 400 && resp.StatusCode != http.StatusRequestedRangeNotSatisfiable {
			return resp, nil
		}
		if !videoMatches(resp, version, first, last, conditional) {
			if version.FileHash != "" || !hongguo || resp.Header.Get("ETag") != "" {
				s.cache.drop(s.gen, key, version)
			}
			if resp.StatusCode == http.StatusOK && request.Header.Get("Range") == "" {
				return f.capture(resp)
			}
			resp.Body.Close()
			return f.cold()
		}
		if !missing && !conditional {
			if _, err = io.CopyN(io.Discard, resp.Body, 1); err != nil {
				resp.Body.Close()
				return nil, err
			}
		}
		if !s.remember(key, version, f.pin) {
			resp.Body.Close()
			return nil, errVideoChanged
		}
		if !missing {
			resp.Body.Close()
		} else {
			body.pending = resp.Body
			body.pendingStart, body.pendingEnd = first, last
		}
	}
	return videoResponse(request, version, start, end, body), nil
}

func videoResponse(request *http.Request, version videoVersion, start, end int64, body io.ReadCloser) *http.Response {
	header := make(http.Header)
	header.Set("Accept-Ranges", "bytes")
	header.Set("Content-Type", version.ContentType)
	if version.ETag != "" {
		header.Set("ETag", version.ETag)
	}
	header.Set("Content-Length", strconv.FormatInt(end-start+1, 10))
	status := http.StatusOK
	if request.Header.Get("Range") != "" {
		status = http.StatusPartialContent
		header.Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, version.Total))
	}
	return &http.Response{Request: request, Header: header, StatusCode: status, ContentLength: end - start + 1, Body: body}
}

type videoSessionRange struct {
	address string
	version videoVersion
	until   time.Time
	start   int64
	data    []byte
}

func (r *videoSessionRange) response(req *http.Request, s *videoSession) *http.Response {
	start, end, ok := cencRequestRange(req.Header.Get("Range"), r.version.Total)
	if !ok || req.Header.Get("If-Range") != "" || start < r.start || end-r.start >= int64(len(r.data)) {
		return nil
	}
	data := r.data[start-r.start : end-r.start+1]
	return videoResponse(req, r.version, start, end, &videoCountBody{ReadCloser: io.NopCloser(bytes.NewReader(data)), count: &s.memory})
}

func videoFreshUntil(h http.Header) time.Time {
	now := time.Now()
	var age int64
	if raw := h.Get("Age"); raw != "" {
		n, err := strconv.ParseUint(raw, 10, 32)
		if err != nil {
			return time.Time{}
		}
		age = int64(n)
	}
	if date, err := http.ParseTime(h.Get("Date")); err == nil {
		age = max(age, int64(now.Sub(date)/time.Second))
	}
	var lifetime int64
	for _, line := range h.Values("Cache-Control") {
		for _, part := range strings.Split(line, ",") {
			name, value, _ := strings.Cut(strings.TrimSpace(part), "=")
			if strings.EqualFold(name, "max-age") {
				n, err := strconv.ParseUint(value, 10, 32)
				if err != nil || lifetime != 0 || int64(n) <= age {
					return time.Time{}
				}
				lifetime = min(int64(n)-age, 300)
			}
		}
	}
	return now.Add(time.Duration(lifetime) * time.Second)
}

var errVideoChanged = errors.New("视频资源已变化，请重新加载")

func (f *videoFetch) upstream(req *http.Request) (*http.Response, error) {
	resp, err := f.stream.nativeRequest(req)
	if err != nil {
		return nil, err
	}
	resp.Body = &videoCountBody{ReadCloser: resp.Body, count: &f.state.network}
	return resp, nil
}

type videoCountBody struct {
	io.ReadCloser
	count *atomic.Int64
}

func (b *videoCountBody) Read(p []byte) (int, error) {
	n, err := b.ReadCloser.Read(p)
	b.count.Add(int64(n))
	return n, err
}

func (f *videoFetch) cold() (*http.Response, error) {
	resp, err := f.upstream(f.request)
	if err != nil {
		return nil, err
	}
	return f.capture(resp)
}

func videoStorable(resp *http.Response) bool {
	h := resp.Header
	for _, line := range h.Values("Cache-Control") {
		for _, part := range strings.Split(line, ",") {
			directive, _, _ := strings.Cut(part, "=")
			switch strings.ToLower(strings.TrimSpace(directive)) {
			case "no-store", "private", "no-cache":
				return false
			}
		}
	}
	for _, line := range h.Values("Vary") {
		for _, field := range strings.Split(line, ",") {
			if !strings.EqualFold(strings.TrimSpace(field), "Accept-Encoding") {
				return false
			}
		}
	}
	return !resp.Uncompressed && (h.Get("Content-Encoding") == "" || strings.EqualFold(h.Get("Content-Encoding"), "identity")) && h.Get("Set-Cookie") == ""
}

func (f *videoFetch) capture(resp *http.Response) (*http.Response, error) {
	req := f.request
	if resp.StatusCode != http.StatusOK && resp.StatusCode != http.StatusPartialContent {
		return resp, nil
	}
	var epoch uint64
	useFile := f.hongguo && f.state.fileVersion.FileHash != ""
	if f.hongguo && !useFile {
		f.state.mu.Lock()
		f.state.localRange = nil
		f.state.rangeEpoch++
		epoch = f.state.rangeEpoch
		f.state.mu.Unlock()
	}
	if f.pin {
		f.state.mu.Lock()
		known, pinned := f.state.verified[f.key]
		f.state.mu.Unlock()
		if pinned && !known.matchesTag(resp.Header.Get("ETag")) {
			resp.Body.Close()
			return nil, errVideoChanged
		}
	}
	if !videoStorable(resp) {
		f.state.skipped("policy")
		return resp, nil
	}
	etag := resp.Header.Get("ETag")
	typ, _, _ := mime.ParseMediaType(resp.Header.Get("Content-Type"))
	if !(strings.HasPrefix(typ, "video/") || strings.HasPrefix(typ, "audio/") || typ == "application/octet-stream" || typ == "application/mp4" || typ == "image/png" && f.asset.transform != "") || strings.Contains(typ, "mpegurl") {
		f.state.skipped("type")
		return resp, nil
	}
	start, end, total := int64(0), resp.ContentLength-1, resp.ContentLength
	if resp.StatusCode == http.StatusPartialContent {
		a, b, size, ok := nativeContentRange(resp.Header.Get("Content-Range"))
		x, y, valid := cencRequestRange(req.Header.Get("Range"), size)
		if !ok || !valid || a != x || b != y || req.Header.Get("Range") == "" || resp.ContentLength >= 0 && resp.ContentLength != b-a+1 {
			return resp, nil
		}
		start, end, total = a, b, size
	} else if total <= 0 || resp.Header.Get("Content-Range") != "" {
		return resp, nil
	}
	version := videoVersion{ETag: etag, ContentType: typ, Total: total}
	switch {
	case useFile:
		version = f.state.fileVersion
		version.ContentType = typ
		if total != version.Total || !version.matchesTag(etag) {
			f.state.rejectReplay()
			f.state.mu.Lock()
			_, verified := f.state.verified[f.key]
			f.state.fileConflict = !verified
			f.state.skip = "file_version_mismatch"
			f.state.mu.Unlock()
			if verified {
				resp.Body.Close()
				return nil, errVideoChanged
			}
			return resp, nil
		}
	case etag == "":
		f.state.skipped("etag_missing")
		if f.hongguo && req.Header.Get("If-Range") == "" {
			if until := videoFreshUntil(resp.Header); until.After(time.Now()) {
				resp.Body = &videoRecording{ReadCloser: resp.Body, fetch: f, version: version, offset: start, end: end, segmentSize: videoSegmentMaxBytes, until: until, epoch: epoch}
			}
		}
		return resp, nil
	case strings.HasPrefix(etag, "W/"):
		f.state.skipped("etag_weak")
		return resp, nil
	case !strings.HasPrefix(etag, `"`):
		f.state.skipped("etag_unquoted")
		return resp, nil
	case len(etag) < 3 || len(etag) > 256 || etag[len(etag)-1] != '"' || strings.ContainsAny(etag[1:len(etag)-1], "\"\r\n\t "):
		f.state.skipped("etag_invalid")
		return resp, nil
	}
	if !f.state.remember(f.key, version, f.pin) {
		resp.Body.Close()
		return nil, errVideoChanged
	}
	resp.Body = f.record(resp.Body, version, start, end)
	return resp, nil
}

func (f *videoFetch) probe(first, last int64, v videoVersion, conditional bool) (*http.Response, error) {
	req := f.request.Clone(f.request.Context())
	if conditional {
		req.Header.Set("If-None-Match", v.ETag)
	} else {
		req.Header.Set("Range", fmt.Sprintf("bytes=%d-%d", first, last))
		if v.ETag != "" {
			req.Header.Set("If-Range", v.ETag)
		}
	}
	return f.upstream(req)
}

func (v videoVersion) matchesTag(tag string) bool {
	if v.FileHash != "" {
		return tag == "" || strings.EqualFold(tag, `"`+v.FileHash+`"`)
	}
	return tag == v.ETag
}

func videoMatches(resp *http.Response, v videoVersion, first, last int64, conditional bool) bool {
	if !videoStorable(resp) || !v.matchesTag(resp.Header.Get("ETag")) {
		return false
	}
	if conditional {
		return resp.StatusCode == http.StatusNotModified
	}
	a, b, total, ok := nativeContentRange(resp.Header.Get("Content-Range"))
	return resp.StatusCode == http.StatusPartialContent && ok && a == first && b == last && total == v.Total && (resp.ContentLength < 0 || resp.ContentLength == b-a+1)
}

type videoRecording struct {
	io.ReadCloser
	fetch       *videoFetch
	version     videoVersion
	offset, end int64
	segmentSize int64
	buf         []byte
	until       time.Time
	epoch       uint64
}

func (f *videoFetch) record(body io.ReadCloser, v videoVersion, start, end int64) io.ReadCloser {
	cache := f.state.cache
	cache.mu.Lock()
	limit := cache.limit
	cache.mu.Unlock()
	size := int64(videoSegmentMaxBytes)
	if limit > 0 && limit <= size {
		size = max(1, limit/2)
	}
	return &videoRecording{ReadCloser: body, fetch: f, version: v, offset: start, end: end, segmentSize: size}
}

func (r *videoRecording) Read(p []byte) (int, error) {
	n, err := r.ReadCloser.Read(p)
	if r.fetch == nil || err != nil && err != io.EOF || r.fetch.request.Context().Err() != nil || int64(n+len(r.buf)) > r.end-r.offset+1 {
		r.buf = nil
		r.fetch = nil
		return n, err
	}
	data := p[:n]
	for len(data) > 0 && r.offset <= r.end {
		size := int(min(r.segmentSize, r.end-r.offset+1))
		if cap(r.buf) < size {
			r.buf = make([]byte, 0, size)
		}
		take := min(len(data), size-len(r.buf))
		r.buf = append(r.buf, data[:take]...)
		data = data[take:]
		if len(r.buf) == size {
			if r.offset == 0 {
				sample := bytes.TrimSpace(bytes.TrimPrefix(r.buf, []byte("\ufeff")))
				if bytes.HasPrefix(sample, []byte("#EXTM3U")) || bytes.HasPrefix(sample, []byte("<")) {
					r.fetch = nil
					r.buf = nil
					break
				}
			}
			s := r.fetch.state
			if r.version.ETag == "" && r.version.FileHash == "" {
				s.mu.Lock()
				if s.rangeEpoch == r.epoch && s.gen == s.cache.generation() && time.Now().Before(r.until) {
					s.localRange = &videoSessionRange{address: r.fetch.request.URL.String(), version: r.version, until: r.until, start: r.offset, data: r.buf}
				}
				s.mu.Unlock()
				r.buf, r.fetch = nil, nil
				break
			}
			if s.cache.store(s.gen, r.fetch.key, r.version, r.offset, r.buf) {
				s.written.Add(int64(size))
			}
			r.offset += int64(size)
			r.buf = r.buf[:0]
		}
	}
	return n, err
}

type videoRangeBody struct {
	fetch                    *videoFetch
	version                  videoVersion
	pos, end                 int64
	data                     []byte
	pending                  io.ReadCloser
	pendingStart, pendingEnd int64
	active                   io.ReadCloser
	activeEnd                int64
}

func (b *videoRangeBody) Close() error {
	if b.pending != nil {
		b.pending.Close()
		b.pending = nil
	}
	if b.active != nil {
		return b.active.Close()
	}
	return nil
}

func (b *videoRangeBody) Read(p []byte) (int, error) {
	if len(p) == 0 {
		return 0, nil
	}
	if b.pos > b.end {
		return 0, io.EOF
	}
	f := b.fetch
	if err := f.request.Context().Err(); err != nil {
		return 0, err
	}
	s := f.state
	p = p[:min(int64(len(p)), b.end-b.pos+1)]
	if b.active == nil && len(b.data) == 0 {
		if b.pending != nil && b.pos == b.pendingStart {
			b.active = f.record(b.pending, b.version, b.pos, b.pendingEnd)
			b.activeEnd = b.pendingEnd
			b.pending = nil
		} else {
			data, next := s.cache.read(s.gen, f.key, b.version, b.pos)
			stop := b.end + 1
			if b.pending != nil {
				stop = min(stop, b.pendingStart)
			}
			if len(data) > 0 {
				b.data = data[:min(int64(len(data)), stop-b.pos)]
			} else if s.replay != nil {
				if current, ok := s.cache.lookup(s.gen, f.key); ok && !current.sameVersion(b.version) {
					return 0, errVideoChanged
				}
				return 0, errPlaybackNetwork
			} else {
				last := min(stop, next) - 1
				resp, err := f.probe(b.pos, last, b.version, false)
				if err != nil {
					return 0, err
				}
				if !videoMatches(resp, b.version, b.pos, last, false) {
					s.rejectReplay()
					resp.Body.Close()
					s.cache.drop(s.gen, f.key, b.version)
					return 0, errVideoChanged
				}
				b.active = f.record(resp.Body, b.version, b.pos, last)
				b.activeEnd = last
			}
		}
	}
	if len(b.data) > 0 {
		n := copy(p, b.data)
		b.data = b.data[n:]
		b.pos += int64(n)
		s.disk.Add(int64(n))
		return n, nil
	}
	n, err := b.active.Read(p[:min(int64(len(p)), b.activeEnd-b.pos+1)])
	b.pos += int64(n)
	if b.pos > b.activeEnd {
		b.active.Close()
		b.active = nil
		if err == io.EOF {
			err = nil
		}
	} else if err == io.EOF {
		err = io.ErrUnexpectedEOF
	}
	return n, err
}
