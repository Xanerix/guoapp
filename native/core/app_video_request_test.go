package core

import (
	"bytes"
	"context"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

type videoOrigin struct {
	address string
	sent    atomic.Int64
	version atomic.Int32
}

type videoCountWriter struct {
	http.ResponseWriter
	origin *videoOrigin
}

func (w videoCountWriter) Write(p []byte) (int, error) {
	n, err := w.ResponseWriter.Write(p)
	w.origin.sent.Add(int64(n))
	return n, err
}

func videoTestOrigin(t *testing.T, data []byte) *videoOrigin {
	t.Helper()
	o := &videoOrigin{}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Query().Get("sign") == "deny" {
			w.WriteHeader(http.StatusForbidden)
			return
		}
		version := o.version.Load()
		if r.URL.Path != "/weak" {
			w.Header().Set("ETag", fmt.Sprintf(`"v%d"`, version))
		} else {
			w.Header().Set("ETag", `W/"weak"`)
		}
		if r.URL.Path == "/private" {
			w.Header().Set("Cache-Control", "no-store")
		}
		if r.URL.Path == "/seg.png" {
			w.Header().Set("Content-Type", "image/png")
		} else if r.URL.Path == "/seg.ts" {
			w.Header().Set("Content-Type", "video/mp2t")
		} else {
			w.Header().Set("Content-Type", "video/mp4")
		}
		body := data
		if version != 0 {
			body = bytes.Repeat([]byte{'z'}, len(data))
		}
		http.ServeContent(videoCountWriter{w, o}, r, "test.mp4", time.Time{}, bytes.NewReader(body))
	}))
	t.Cleanup(srv.Close)
	o.address = srv.URL
	return o
}

func videoTestEngine(t *testing.T, dir string) *nativeEngine {
	t.Helper()
	e := &nativeEngine{downloader: &Downloader{client: http.DefaultClient}, videoCache: newVideoCache(dir)}
	e.videoCache.setLimit(512 << 20)
	s, err := e.streamServer()
	if err != nil {
		t.Fatal(err)
	}
	t.Cleanup(func() { s.server.Close(); e.videoCache.clear() })
	return e
}

func videoTestGet(t *testing.T, address, rng string, status int, want []byte) {
	t.Helper()
	req, err := http.NewRequest(http.MethodGet, address, nil)
	if err != nil {
		t.Fatal(err)
	}
	if rng != "" {
		req.Header.Set("Range", rng)
	}
	resp, err := http.DefaultClient.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	got, err := io.ReadAll(resp.Body)
	if err != nil || resp.StatusCode != status || want != nil && !bytes.Equal(got, want) {
		t.Fatalf("%s status=%d len=%d want=%d err=%v", rng, resp.StatusCode, len(got), len(want), err)
	}
	if status == 206 && (!strings.HasPrefix(resp.Header.Get("Content-Range"), "bytes ") || resp.ContentLength != int64(len(want))) {
		t.Fatal(resp.Header)
	}
}

func TestVideoRequestOneMiBCache(t *testing.T) {
	e := videoTestEngine(t, t.TempDir())
	e.videoCache.setLimit(1 << 20)
	data := bytes.Repeat([]byte("a"), 2<<20)
	o := videoTestOrigin(t, data)
	media := ProviderMedia{Quality: 1080, URL: o.address + "/media"}
	url, token := e.stream.openEpisode("hongguo", "small", media)
	videoTestGet(t, url, "bytes=0-1048575", 206, data[:1<<20])
	e.stream.nativeRelease(token)
	o.sent.Store(0)
	url, token = e.stream.openEpisode("hongguo", "small", media)
	videoTestGet(t, url, "bytes=983040-1048575", 206, data[983040:1<<20])
	e.stream.nativeRelease(token)
	if n := o.sent.Load(); n != 1 {
		t.Fatalf("expected only a version probe, got %d bytes", n)
	}
	if size := nativeTreeSize(e.videoCache.directory); size == 0 || size > 1<<20 {
		t.Fatalf("unexpected cache size: %d", size)
	}
}

func TestVideoRequestSwitchAndRestart(t *testing.T) {
	dir := t.TempDir()
	e := videoTestEngine(t, dir)
	a := bytes.Repeat([]byte("0123456789"), 300000)
	o := videoTestOrigin(t, a)
	open := func(id, query string) (string, string) {
		return e.stream.openEpisode("hongguo", id, ProviderMedia{Quality: 1080, URL: o.address + "/media?" + query})
	}
	url, token := open("a", "sign=1")
	videoTestGet(t, url, "bytes=0-99999", 206, a[:100000])
	videoTestGet(t, url, "bytes=120000-159999", 206, a[120000:160000])
	e.stream.nativeRelease(token)
	url, token = open("b", "sign=1")
	videoTestGet(t, url, "bytes=0-99999", 206, a[:100000])
	e.stream.nativeRelease(token)
	if n := o.sent.Swap(0); n != 240000 {
		t.Fatalf("wrong episode isolation: %d", n)
	}
	url, token = open("a", "sign=2")
	videoTestGet(t, url, "bytes=50000-179999", 206, a[50000:180000])
	e.stream.nativeRelease(token)
	if n := o.sent.Swap(0); n != 40000 {
		t.Fatalf("expected two gaps, got %d bytes", n)
	}
	e = videoTestEngine(t, dir)
	url, token = open("a", "sign=3")
	videoTestGet(t, url, "bytes=0-179999", 206, a[:180000])
	videoTestGet(t, url, "bytes=100-500", 206, a[100:501])
	e.stream.nativeRelease(token)
	if n := o.sent.Swap(0); n != 1 {
		t.Fatalf("expected version check after restart, got %d", n)
	}
	url, token = open("a", "sign=deny")
	videoTestGet(t, url, "bytes=0-99999", 403, nil)
	e.stream.nativeRelease(token)
	o.version.Store(1)
	url, token = open("a", "sign=4")
	videoTestGet(t, url, "bytes=0-99999", 206, bytes.Repeat([]byte{'z'}, 100000))
	e.stream.nativeRelease(token)
	if o.sent.Load() < 100000 {
		t.Fatal("version change did not refetch")
	}
}

func TestVideoRequestHongguoRotatingCDN(t *testing.T) {
	dir := t.TempDir()
	data := bytes.Repeat([]byte("x"), 256<<10)
	first, second := videoTestOrigin(t, data), videoTestOrigin(t, data)
	e := videoTestEngine(t, dir)
	read := func(origin *videoOrigin, path string, want []byte, traffic int64) {
		t.Helper()
		entry, token := e.stream.openEpisode("hongguo", "series\x00chapter", ProviderMedia{URL: origin.address + path, Quality: 1080})
		defer e.stream.nativeRelease(token)
		videoTestGet(t, entry, "bytes=0-65535", 206, want)
		stats := &e.stream.sessions[token].video
		if n := stats.network.Load(); n != traffic {
			t.Fatalf("%s upstream=%d want=%d", path, n, traffic)
		}
		if stats.written.Load()+stats.disk.Load() != 65536 {
			t.Fatalf("%s written=%d disk=%d", path, stats.written.Load(), stats.disk.Load())
		}
	}
	read(first, "/old/movie?ft=one&l=1", data[:65536], 65536)
	e = videoTestEngine(t, dir)
	read(second, "/new/file?ft=two&l=2&btag=3&pdp=y", data[:65536], 1)
	entry, token := e.stream.openEpisode("hongguo", "series\x00chapter", ProviderMedia{URL: second.address + "/blocked?sign=deny", Quality: 1080})
	videoTestGet(t, entry, "bytes=0-65535", 403, nil)
	e.stream.nativeRelease(token)
	second.version.Store(1)
	read(second, "/replaced", bytes.Repeat([]byte("z"), 65536), 65536)
}

func TestVideoRequestHongguoFileVersion(t *testing.T) {
	const hash = "0123456789abcdef0123456789abcdef"
	data := []byte("abcdefghijklmnop")
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Header.Get("If-Range") != "" {
			t.Error("file hash sent as If-Range")
		}
		body := data
		switch r.URL.Path {
		case "/tag":
			w.Header().Set("ETag", `"`+strings.ToUpper(hash)+`"`)
		case "/denied":
			w.WriteHeader(http.StatusForbidden)
			return
		case "/new":
			body = bytes.Repeat([]byte{'n'}, len(data))
		case "/conflict":
			w.Header().Set("ETag", `"different"`)
			body = bytes.Repeat([]byte{'x'}, len(data))
		case "/size":
			body = []byte("longer than expected")
		case "/private":
			w.Header().Set("Cache-Control", "no-store")
		}
		w.Header().Set("Content-Type", "video/mp4")
		http.ServeContent(w, r, "video.mp4", time.Time{}, bytes.NewReader(body))
	}))
	defer srv.Close()
	dir := t.TempDir()
	e := videoTestEngine(t, dir)
	read := func(path, id string, start int, want []byte, disk, written int64) {
		t.Helper()
		m := jsMedia{URL: srv.URL + path, Quality: 1080, FileHash: id, FileSize: int64(len(data))}.providerMedia()
		entry, token := e.stream.openEpisode("hongguo", "episode", m)
		defer e.stream.nativeRelease(token)
		status := 206
		if want == nil {
			status = 403
		}
		videoTestGet(t, entry, fmt.Sprintf("bytes=%d-15", start), status, want)
		s := &e.stream.sessions[token].video
		if s.disk.Load() != disk || s.written.Load() != written || disk == 16 && s.network.Load() != 1 {
			t.Fatalf("%s disk=%d written=%d network=%d", path, s.disk.Load(), s.written.Load(), s.network.Load())
		}
	}
	read("/plain", hash, 8, data[8:], 0, 8)
	e = videoTestEngine(t, dir)
	read("/tag?other=1", hash, 0, data, 8, 8)
	read("/rotated", hash, 0, data, 16, 0)
	read("/denied", hash, 0, nil, 0, 0)
	read("/new", strings.Repeat("b", 32), 0, bytes.Repeat([]byte{'n'}, 16), 0, 16)
	read("/private", hash, 0, data, 0, 0)
	read("/size", hash, 0, []byte("longer than expe"), 0, 0)
	read("/plain", hash, 0, data, 0, 16)
	read("/conflict", hash, 0, bytes.Repeat([]byte{'x'}, 16), 0, 0)
	read("/plain", "not-a-hash", 0, data, 0, 0)
}

func TestVideoRequestHongguoFileConflictFallsBack(t *testing.T) {
	e := videoTestEngine(t, t.TempDir())
	data := []byte("0123456789")
	o := videoTestOrigin(t, data)
	m := ProviderMedia{URL: o.address + "/weak", FileHash: strings.Repeat("a", 32), FileSize: 10, CENCKey: []byte("0123456789abcdef")}
	_, token := e.stream.openEpisode("hongguo", "episode", m)
	defer e.stream.nativeRelease(token)
	session := e.stream.sessions[token]
	for _, start := range []int64{0, 5} {
		resp, _, err := e.stream.cencRange(context.Background(), session, m.URL, start, start+4)
		if err != nil {
			t.Fatal(err)
		}
		got, err := io.ReadAll(resp.Body)
		resp.Body.Close()
		if err != nil || !bytes.Equal(got, data[start:start+5]) {
			t.Fatal("missing upstream data")
		}
	}
	if session.video.written.Load() != 0 || o.sent.Load() != 10 {
		t.Fatal("conflicting file version reused")
	}
}

func TestVideoRequestHongguoSessionRanges(t *testing.T) {
	data := bytes.Repeat([]byte("0123456789abcdef"), 8192)
	var calls atomic.Int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		w.Header().Set("Cache-Control", "max-age=2592000")
		w.Header().Set("Content-Type", "video/mp4")
		http.ServeContent(w, r, "video.mp4", time.Time{}, bytes.NewReader(data))
	}))
	defer srv.Close()
	dir := t.TempDir()
	e := videoTestEngine(t, dir)
	open := func() (string, string) {
		return e.stream.openEpisode("hongguo", "episode", ProviderMedia{URL: srv.URL, Quality: 1080})
	}
	entry, token := open()
	videoTestGet(t, entry, "bytes=0-65535", 206, data[:65536])
	videoTestGet(t, entry, "bytes=0-65535", 206, data[:65536])
	videoTestGet(t, entry, "bytes=64-127", 206, data[64:128])
	if n := calls.Load(); n != 1 {
		t.Fatalf("repeated requests reached CDN %d times", n)
	}
	videoTestGet(t, entry, "bytes=65530-65539", 206, data[65530:65540])
	if n := calls.Load(); n != 2 {
		t.Fatalf("partial overlap must use one fresh response: %d", n)
	}
	e.stream.nativeRelease(token)
	entry, token = open()
	defer e.stream.nativeRelease(token)
	videoTestGet(t, entry, "bytes=0-65535", 206, data[:65536])
	e.videoCache.clear()
	videoTestGet(t, entry, "bytes=0-65535", 206, data[:65536])
	if calls.Load() != 4 || nativeTreeSize(dir) != 0 {
		t.Fatalf("session leak: calls=%d bytes=%d", calls.Load(), nativeTreeSize(dir))
	}
}

func TestVideoRequestSessionRangePolicy(t *testing.T) {
	for _, tc := range []struct{ source, policy, age, tag string }{
		{"other", "max-age=60", "0", ""},
		{"hongguo", "", "0", ""},
		{"hongguo", "max-age=60", "60", ""},
		{"hongguo", "max-age=60, no-store", "0", ""},
		{"hongguo", "max-age=60", "0", `W/"weak"`},
		{"hongguo", "max-age=60", "0", "bare"},
	} {
		t.Run(fmt.Sprint(tc), func(t *testing.T) {
			e := videoTestEngine(t, t.TempDir())
			data := []byte("0123456789")
			srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
				w.Header().Set("Content-Type", "video/mp4")
				w.Header().Set("Cache-Control", tc.policy)
				w.Header().Set("Age", tc.age)
				w.Header().Set("ETag", tc.tag)
				http.ServeContent(w, r, "video.mp4", time.Time{}, bytes.NewReader(data))
			}))
			defer srv.Close()
			entry, token := e.stream.openEpisode(tc.source, "episode", ProviderMedia{URL: srv.URL, Quality: 1080})
			defer e.stream.nativeRelease(token)
			for range 2 {
				videoTestGet(t, entry, "bytes=0-9", 206, data)
			}
			stats := &e.stream.sessions[token].video
			if stats.network.Load() != 20 || stats.memory.Load() != 0 || stats.written.Load() != 0 {
				t.Fatal("ineligible response cached")
			}
		})
	}
}

func TestVideoRequestPrivacyAndPreload(t *testing.T) {
	e := videoTestEngine(t, t.TempDir())
	data := bytes.Repeat([]byte("a"), 2<<20)
	o := videoTestOrigin(t, data)
	for _, path := range []string{"/private", "/weak", "/media"} {
		if path == "/media" {
			e.syncIncognito("all", false)
		}
		o.sent.Store(0)
		url, token := e.stream.nativeOpen("test", ProviderMedia{URL: o.address + path})
		for range 2 {
			videoTestGet(t, url, "bytes=0-99", 206, data[:100])
		}
		e.stream.nativeRelease(token)
		if n := o.sent.Load(); n != 200 {
			t.Errorf("%s bypass sent=%d", path, n)
		}
	}
	e.syncIncognito("off", true)
	o.sent.Store(0)
	url, token := e.stream.nativeOpen("test", ProviderMedia{URL: o.address + "/media"})
	e.stream.nativePrefetch(context.Background(), token, url, 0)
	videoTestGet(t, url, "", 200, data)
	e.stream.nativeRelease(token)
	if n := o.sent.Swap(0); n != int64(len(data)) {
		t.Fatalf("preload traffic %d", n)
	}
	url, token = e.stream.nativeOpen("test", ProviderMedia{URL: o.address + "/media"})
	videoTestGet(t, url, "bytes=-512", 206, data[len(data)-512:])
	e.stream.nativeRelease(token)
	if n := o.sent.Load(); n != 1 {
		t.Fatalf("expected cached suffix, got %d", n)
	}
}

func TestVideoRequestVODOnly(t *testing.T) {
	e := videoTestEngine(t, t.TempDir())
	data := bytes.Repeat([]byte("a"), 1024)
	o := videoTestOrigin(t, data)
	for _, vod := range []bool{false, true} {
		o.sent.Store(0)
		playlist := "#EXTM3U\n#EXTINF:4,\nseg.ts\n"
		if vod {
			playlist += "#EXT-X-ENDLIST\n"
		}
		for range 2 {
			entry, token := e.stream.nativeOpen("test", ProviderMedia{URL: o.address + "/index.m3u8", Playlist: playlist})
			resp, err := http.Get(entry)
			if err != nil {
				t.Fatal(err)
			}
			body, err := io.ReadAll(resp.Body)
			resp.Body.Close()
			if err != nil {
				t.Fatal(err)
			}
			var segment string
			for _, line := range strings.Split(string(body), "\n") {
				if strings.HasPrefix(line, "http") {
					segment = line
				}
			}
			videoTestGet(t, segment, "", 200, data)
			e.stream.nativeRelease(token)
		}
		want := int64(2048)
		if vod {
			want = 1024
		}
		if n := o.sent.Load(); n != want {
			t.Errorf("vod=%v sent=%d", vod, n)
		}
	}
}

func TestVideoRequestWrappedSegment(t *testing.T) {
	ts := testTransportStream()
	wrapped := testWrappedPNG(ts, false)
	o := videoTestOrigin(t, wrapped)
	e := videoTestEngine(t, t.TempDir())
	m := ProviderMedia{URL: o.address + "/index.m3u8", Playlist: "#EXTM3U\n#EXTINF:5,\nseg.png\n#EXT-X-ENDLIST\n", MediaTransform: MediaTransform{Segment: "pngChunk:roUd"}}
	for range 2 {
		entry, token := e.stream.nativeOpen("test", m)
		w := httptest.NewRecorder()
		e.stream.nativeServe(w, httptest.NewRequest(http.MethodGet, entry, nil))
		segment := strings.Split(w.Body.String(), "\n")[2]
		videoTestGet(t, segment, "bytes=188-375", 206, ts[188:376])
		e.stream.nativeRelease(token)
	}
	if got := o.sent.Load(); got != int64(len(wrapped)) {
		t.Fatalf("wrapped segment: transferred %d, want %d", got, len(wrapped))
	}
}

func TestVideoRequestCENC(t *testing.T) {
	key := []byte("0123456789abcdef")
	_, _, media := cencTestFile(key, nil, [2]uint32{})
	second := uint32(media + 40 + 33 + len("gap between chunks"))
	file, plain, _ := cencTestFile(key, nil, [2]uint32{uint32(media), second})
	o := videoTestOrigin(t, file)
	e := videoTestEngine(t, t.TempDir())
	m := ProviderMedia{URL: o.address + "/video", CENCKey: key}
	entry, token := e.stream.nativeOpen("test", m)
	videoTestGet(t, entry, "", 200, file)
	e.stream.nativeRelease(token)
	entry, token = e.stream.nativeOpen("test", m)
	videoTestGet(t, entry+"?decrypt=1", fmt.Sprintf("bytes=%d-", media), 206, plain)
	e.stream.nativeRelease(token)
	if n := o.sent.Load(); n != int64(len(file))+1 {
		t.Fatalf("CENC sent=%d, file=%d", n, len(file))
	}
}

func TestVideoRequestInvalidationDuringRead(t *testing.T) {
	for _, action := range []string{"clear", "delete", "incognito", "disable"} {
		t.Run(action, func(t *testing.T) {
			dir := t.TempDir()
			engine := testDataEngine(t, t.TempDir(), dir, t.TempDir())
			engine.videoCache = newVideoCache(dir)
			t.Cleanup(engine.videoCache.clear)
			engine.videoCache.setLimit(512 << 20)
			engine.downloader = &Downloader{client: http.DefaultClient}
			stream, err := engine.streamServer()
			if err != nil {
				t.Fatal(err)
			}
			defer stream.server.Close()
			data := bytes.Repeat([]byte("x"), 2<<20)
			origin := videoTestOrigin(t, data)
			_, token := stream.nativeOpen("test", ProviderMedia{URL: origin.address + "/media"})
			defer stream.nativeRelease(token)
			req, _ := http.NewRequest("GET", origin.address+"/media", nil)
			resp, err := stream.videoRequest(stream.sessions[token], nativeStreamAsset{kind: "media"}, req)
			if err != nil {
				t.Fatal(err)
			}
			defer resp.Body.Close()
			if _, err := io.CopyN(io.Discard, resp.Body, 1<<20); err != nil {
				t.Fatal(err)
			}
			before := engine.cacheBytes()
			if before < 1<<20 {
				t.Fatalf("expected a complete chunk, got %d", before)
			}
			switch action {
			case "clear":
				err = engine.clearCache()
			case "delete":
				_, err = engine.deleteAllData()
			case "incognito":
				engine.syncIncognito("all", false)
				engine.syncIncognito("off", true)
			case "disable":
				engine.videoCache.setLimit(0)
			}
			if err != nil {
				t.Fatal(err)
			}
			if _, err = io.Copy(io.Discard, resp.Body); err != nil {
				t.Fatal(err)
			}
			expected := int64(0)
			if action == "incognito" {
				expected = before
			}
			if n := engine.cacheBytes(); n != expected {
				t.Fatalf("invalidated writer: got %d bytes want %d", n, expected)
			}
		})
	}
}

func TestVideoRequestRejectsBadRanges(t *testing.T) {
	for _, tc := range []struct {
		name, value, body string
		length            int64
	}{
		{"truncated", "bytes 0-3/8", "abc", 4},
		{"wrong offset", "bytes 1-4/8", "abcd", 4},
		{"wrong length", "bytes 0-3/8", "abcd", 6},
		{"malformed", "bytes 0-3/1", "abcd", 4},
		{"playlist", "bytes 0-3/8", "<htm", 4},
	} {
		t.Run(tc.name, func(t *testing.T) {
			dir := t.TempDir()
			cache := newVideoCache(dir)
			cache.setLimit(512 << 20)
			reply := &preloadResponse{status: http.StatusPartialContent, length: tc.length, header: http.Header{"Content-Type": {"video/mp4"}, "Content-Range": {tc.value}, "Etag": {`"test"`}}, data: []byte(tc.body)}
			stream := &nativeStreamServer{downloader: reply.downloader(), videoCache: cache}
			session := &nativeStreamSession{source: "test"}
			session.video.init(stream, session, "", ProviderMedia{})
			req, _ := http.NewRequest("GET", "https://example.test/test.mp4", nil)
			req.Header.Set("Range", "bytes=0-3")
			resp, err := stream.videoRequest(session, nativeStreamAsset{kind: "media"}, req)
			if err != nil {
				t.Fatal(err)
			}
			_, _ = io.Copy(io.Discard, resp.Body)
			resp.Body.Close()
			if n := nativeTreeSize(dir); n != 0 {
				t.Fatalf("unexpected cache bytes %d", n)
			}
		})
	}
}

func TestVideoRequestCancelAndContinue(t *testing.T) {
	e := videoTestEngine(t, t.TempDir())
	data := bytes.Repeat([]byte("x"), 2<<20)
	o := videoTestOrigin(t, data)
	m := ProviderMedia{URL: o.address + "/media"}
	_, token := e.stream.nativeOpen("test", m)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	req, _ := http.NewRequestWithContext(ctx, "GET", m.URL, nil)
	resp, err := e.stream.videoRequest(e.stream.sessions[token], nativeStreamAsset{kind: "media", address: m.URL}, req)
	if err != nil {
		t.Fatal(err)
	}
	if _, err := io.CopyN(io.Discard, resp.Body, (1<<20)+512); err != nil {
		t.Fatal(err)
	}
	cancel()
	resp.Body.Close()
	e.stream.nativeRelease(token)
	url, token := e.stream.nativeOpen("test", m)
	defer e.stream.nativeRelease(token)
	videoTestGet(t, url, "", 200, data)
	stats := &e.stream.sessions[token].video
	if stats.disk.Load() != 1<<20 || stats.network.Load() != 1<<20 {
		t.Fatalf("cancelled download disk=%d network=%d", stats.disk.Load(), stats.network.Load())
	}
}

func TestVideoRequestIsolatesCredentialsAndQuality(t *testing.T) {
	e := videoTestEngine(t, t.TempDir())
	data := bytes.Repeat([]byte("x"), 1024)
	o := videoTestOrigin(t, data)
	for _, m := range []ProviderMedia{
		{URL: o.address + "/media", Quality: 720},
		{URL: o.address + "/media", Quality: 1080},
		{URL: o.address + "/media", Quality: 720, Credentials: &MediaCredentials{Origin: o.address, Cookie: "session=test"}},
		{URL: o.address + "/media?codec=other", Quality: 720},
	} {
		entry, token := e.stream.openEpisode("hongguo", "same", m)
		videoTestGet(t, entry, "", 200, data)
		e.stream.nativeRelease(token)
		if n := o.sent.Swap(0); n != int64(len(data)) {
			t.Fatalf("unexpected cross-resource reuse, got %d", n)
		}
	}
}

func TestVideoRequestOverlappingReads(t *testing.T) {
	e := videoTestEngine(t, t.TempDir())
	data := bytes.Repeat([]byte("0123456789abcdefg"), 10000)
	o := videoTestOrigin(t, data)
	url, token := e.stream.nativeOpen("test", ProviderMedia{URL: o.address + "/media"})
	defer e.stream.nativeRelease(token)
	videoTestGet(t, url, "bytes=1234-8000", 206, data[1234:8001])
	t.Run("overlap", func(t *testing.T) {
		for i := range 8 {
			t.Run(fmt.Sprint(i), func(t *testing.T) {
				t.Parallel()
				start := i * 333
				end := 150000 + i*100
				videoTestGet(t, url, fmt.Sprintf("bytes=%d-%d", start, end), 206, data[start:end+1])
			})
		}
	})
	videoTestGet(t, url, "", 200, data)
}
