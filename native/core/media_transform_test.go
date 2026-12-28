package core

import (
	"bytes"
	"compress/zlib"
	"context"
	"encoding/binary"
	"hash/crc32"
	"io"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func testPNGChunk(name string, data []byte) []byte {
	b := binary.BigEndian.AppendUint32(nil, uint32(len(data)))
	b = append(b, name...)
	b = append(b, data...)
	return binary.BigEndian.AppendUint32(b, crc32.ChecksumIEEE(b[4:]))
}

func testWrappedPNG(body []byte, compressed bool) []byte {
	b := append([]byte("\x89PNG\r\n\x1a\n"), testPNGChunk("IHDR", make([]byte, 13))...)
	if body != nil {
		payload := append([]byte{0}, body...)
		if compressed {
			var buf bytes.Buffer
			buf.WriteByte(1)
			w := zlib.NewWriter(&buf)
			_, _ = w.Write(body)
			_ = w.Close()
			payload = buf.Bytes()
		}
		b = append(b, testPNGChunk("roUd", payload)...)
	}
	return append(b, testPNGChunk("IEND", nil)...)
}

func testTransportStream() []byte {
	packet := make([]byte, 188)
	packet[0] = 0x47
	packet[3] = 0x10
	return bytes.Repeat(packet, 8)
}

func TestHLSTransformValidation(t *testing.T) {
	for _, bad := range []MediaTransform{{Playlist: "pngPrefix"}, {Playlist: "pngChunk:IDAT"}, {Segment: "pngChunk:bad"}, {Segment: "unknown"}} {
		if bad.validate() == nil {
			t.Fatalf("accepted %+v", bad)
		}
	}
	ctx := context.Background()
	ts := testTransportStream()
	badCRC := testWrappedPNG(ts, false)
	badCRC[45] ^= 1
	truncated := testWrappedPNG(ts, true)
	truncated = truncated[:len(truncated)-3]
	oversize := testWrappedPNG(ts, false)
	binary.BigEndian.PutUint32(oversize[33:], 0xffffffff)
	badTS := bytes.Clone(ts)
	badTS[188*4] = 0
	for name, data := range map[string][]byte{"bad CRC": badCRC, "truncated": truncated, "chunk length": oversize, "invalid TS": testWrappedPNG(badTS, true), "empty": testWrappedPNG(nil, false), "html": []byte("<html>failed</html>"), "deflate limit": testWrappedPNG(bytes.Repeat(ts, 16), true)} {
		if _, err := decodeHLS(ctx, data, "pngChunk:roUd", false, 4096); err == nil {
			t.Errorf("accepted %s", name)
		}
	}
	if _, err := decodeHLS(ctx, testWrappedPNG(ts, true), "pngChunk:roUd", true, 4096); err == nil {
		t.Fatal("accepted video as playlist")
	}
	if _, err := decodeHLS(ctx, testWrappedPNG(nil, false), "pngPrefix", false, 4096); err == nil {
		t.Fatal("accepted standalone PNG")
	}
	if b, err := decodeHLS(ctx, ts, "pngPrefix", false, 4096); err != nil || !bytes.Equal(b, ts) {
		t.Fatalf("plain TS changed: %v", err)
	}
	cancelled, cancel := context.WithCancel(ctx)
	cancel()
	if _, err := decodeHLS(cancelled, testWrappedPNG(ts, true), "pngChunk:roUd", false, 4096); err != context.Canceled {
		t.Fatalf("cancel: %v", err)
	}
}

func TestHLSTransformMixedPlaylist(t *testing.T) {
	const manifest = `#EXTM3U
#EXTINF:1,
#EXT-X-BYTERANGE:188@0
same.jpg
#EXTINF:1,
same.jpg
#EXT-X-KEY:METHOD=AES-128,URI="key.key"
#EXTINF:1,
encrypted.jpg
#EXT-X-KEY:METHOD=NONE
#EXTINF:1,
next.png
#EXTINF:1,
subtitle.vtt
#EXT-X-MAP:URI="init.mp4"
#EXTINF:1,
fragment.bin
#EXT-X-ENDLIST`
	for _, rule := range []string{"", "pngPrefix"} {
		media := ProviderMedia{URL: "https://cdn.example/a.m3u8", Playlist: manifest, MediaTransform: MediaTransform{Segment: rule}}
		s := &nativeStreamSession{assets: map[string]nativeStreamAsset{}, transform: media.MediaTransform}
		stream := &nativeStreamServer{downloader: &Downloader{}}
		result, err := stream.nativeRewrite("test", s, manifest, media.URL)
		if err != nil || !strings.Contains(result, "#EXT-X-BYTERANGE:188@0") {
			t.Fatalf("rewrite: %v %s", err, result)
		}
		manager := &nativeDownloads{}
		bundle, err := manager.downloadBundle(context.Background(), media, 0)
		if err != nil {
			t.Fatal(err)
		}
		want := 0
		if rule != "" {
			want = 2
		}
		played, saved := 0, 0
		for _, a := range s.assets {
			if a.transform != "" {
				played++
			}
		}
		for _, a := range bundle.assets {
			if a.transform != "" {
				saved++
			}
		}
		if saved != want || played != want || len(bundle.assets) != len(s.assets) {
			t.Fatalf("rule %q: saved=%d played=%d, want %d", rule, saved, played, want)
		}
	}
}

func TestHLSTransformWarmDownloadAndCast(t *testing.T) {
	ctx := context.Background()
	ts := testTransportStream()
	const master = "#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=123456\nsub/index.png\n"
	const child = "#EXTM3U\n#EXTINF:5,\na.jpg\n#EXTINF:5,\nb.jpg\n#EXT-X-ENDLIST\n"
	var calls atomic.Int32
	files := map[string][]byte{"/master.png": testWrappedPNG([]byte(master), true), "/sub/index.png": testWrappedPNG([]byte(child), false), "/sub/a.jpg": testWrappedPNG(ts, true), "/sub/b.jpg": testWrappedPNG(ts, false)}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		calls.Add(1)
		if r.Header.Get("Referer") != "https://site.example/page" || r.Header.Get("Range") != "" {
			t.Errorf("unexpected headers for %s", r.URL.Path)
		}
		if b, ok := files[r.URL.Path]; ok {
			w.Header().Set("Content-Type", "image/png")
			w.Header().Set("ETag", "\"image\"")
			_, _ = w.Write(b)
			return
		}
		http.NotFound(w, r)
	}))
	defer srv.Close()
	d := &Downloader{client: srv.Client()}
	rules := MediaTransform{Playlist: "pngChunk:roUd", Segment: "pngChunk:roUd"}
	media := ProviderMedia{URL: srv.URL + "/master.png", Referer: "https://site.example/page", MediaTransform: rules}
	stream, err := newNativeStreamServer(d)
	if err != nil {
		t.Fatal(err)
	}
	defer stream.server.Close()
	entry, token := stream.nativeOpen("test", media)
	defer stream.nativeRelease(token)
	if n := stream.nativePrefetch(ctx, token, entry, 0); n <= int64(2*len(ts)) || calls.Load() != 4 {
		t.Fatalf("warm: %d calls=%d", n, calls.Load())
	}
	serve := func(url string) *httptest.ResponseRecorder {
		w := httptest.NewRecorder()
		req := httptest.NewRequest("GET", url, nil)
		req.Host = "cast.example:8080"
		stream.nativeServe(w, req)
		return w
	}
	next := func(address string) string {
		w := serve(address)
		lines := strings.Split(w.Body.String(), "\n")
		if w.Code != 200 || len(lines) < 3 || !strings.HasPrefix(lines[2], "http://cast.example:8080/") {
			t.Fatalf("cast playlist: %d %.80s", w.Code, w.Body.String())
		}
		return lines[2]
	}
	segment := serve(next(next(entry)))
	if !bytes.Equal(segment.Body.Bytes(), ts) || segment.Header().Get("ETag") != "" || calls.Load() != 4 {
		t.Fatalf("cached segment: %d, calls=%d", segment.Code, calls.Load())
	}
	manager := &nativeDownloads{root: t.TempDir(), engine: &nativeEngine{downloader: d}}
	job := nativeDownloadJob{ID: "wrapped"}
	download, err := manager.transferMedia(ctx, job, media)
	if err != nil || !manager.rawFilesValid(nativeDownloadRecord{nativeDownloadJob: job, File: download.file}) {
		t.Fatalf("download: %v", err)
	}
	segments, err := filepath.Glob(filepath.Join(manager.jobDirectory(job), "*.ts"))
	if err != nil || len(segments) != 2 {
		t.Fatalf("downloaded segments: %v %v", segments, err)
	}
	for _, path := range segments {
		b, err := os.ReadFile(path)
		if err != nil || !bytes.Equal(b, ts) {
			t.Fatalf("offline segment %v", err)
		}
	}
}

func TestHLSTransformHostAndDiagnostics(t *testing.T) {
	ts := testTransportStream()
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/index.png" {
			_, _ = w.Write(testWrappedPNG([]byte("#EXTM3U\n#EXTINF:5,\nclip.jpg?token=never-log-this\n#EXT-X-ENDLIST"), true))
			return
		}
		_, _ = w.Write(append(testWrappedPNG(nil, false), ts...))
	}))
	defer srv.Close()
	d := &Downloader{client: srv.Client(), diagnostics: newDiagnosticLog(t.TempDir())}
	d.setIncognitoMode("off")
	module, err := readModule(writeTestModule(t, `{"id":"wraptest","name":"test","runtime":"js","api":1,"adult":false,"hosts":["cdn.example"]}`, `
module.exports={resolveMedia(){const media={url:"`+srv.URL+`/index.png",mediaTransform:{playlist:"pngChunk:roUd",segment:"pngPrefix"}};
const result=host.fetchPlaylist(media);const prepared=host.prepareWebMedia(media,"test");if(result.playlist!==prepared.playlist) throw Error("playlist mismatch");return prepared;}};`))
	if err != nil {
		t.Fatal(err)
	}
	media, err := module.provider(d).ResolveMedia(context.Background(), Task{})
	if err != nil || media.MediaTransform.Segment != "pngPrefix" || !strings.HasPrefix(media.Playlist, "#EXTM3U") {
		t.Fatalf("host: %v", err)
	}
	stream, err := newNativeStreamServer(d)
	if err != nil {
		t.Fatal(err)
	}
	defer stream.server.Close()
	entry, token := stream.nativeOpen("test", media)
	defer stream.nativeRelease(token)
	get := func(url string) []byte {
		w := httptest.NewRecorder()
		stream.nativeServe(w, httptest.NewRequest(http.MethodGet, url, nil))
		if w.Code != http.StatusOK {
			t.Fatalf("response: %d", w.Code)
		}
		return w.Body.Bytes()
	}
	url := strings.Split(string(get(entry)), "\n")[2]
	for range 2 {
		if !bytes.Equal(get(url), ts) {
			t.Fatal("wrong payload")
		}
	}
	log, err := os.ReadFile(d.diagnostics.path)
	if err != nil || !bytes.Contains(log, []byte("reused=true")) || bytes.Contains(log, []byte("never-log-this")) || bytes.Contains(log, []byte(token)) {
		t.Fatalf("unexpected diagnostic: %v %s", err, log)
	}
	d.setIncognitoMode("all")
	get(url)
	after, err := os.ReadFile(d.diagnostics.path)
	if err != nil || !bytes.Equal(log, after) {
		t.Fatal("incognito logged a request")
	}
}

func TestHLSTransformPrefixStreamsBeforeEOF(t *testing.T) {
	ts := bytes.Repeat(testTransportStream(), 32)
	wrapped := append(testWrappedPNG(nil, false), ts...)
	resume := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", strconv.Itoa(len(wrapped)))
		_, _ = w.Write(wrapped[:8192])
		w.(http.Flusher).Flush()
		select {
		case <-resume:
			_, _ = w.Write(wrapped[8192:])
		case <-r.Context().Done():
		}
	}))
	defer srv.Close()
	stream, err := newNativeStreamServer(&Downloader{client: srv.Client()})
	if err != nil {
		t.Fatal(err)
	}
	defer stream.server.Close()
	entry, token := stream.nativeOpen("test", ProviderMedia{URL: srv.URL + "/test.m3u8", Playlist: "#EXTM3U\n#EXTINF:3,\na.jpg\n#EXT-X-ENDLIST", MediaTransform: MediaTransform{Segment: "pngPrefix"}})
	defer stream.nativeRelease(token)
	w := httptest.NewRecorder()
	stream.nativeServe(w, httptest.NewRequest("GET", entry, nil))
	url := strings.Split(w.Body.String(), "\n")[2]
	req, err := http.NewRequest(http.MethodGet, url, nil)
	if err != nil {
		t.Fatal(err)
	}
	req.Header.Set("Range", "bytes=0-")
	client := http.Client{Timeout: 4 * time.Second}
	resp, err := client.Do(req)
	if err != nil {
		t.Fatal(err)
	}
	defer resp.Body.Close()
	first := make([]byte, 188)
	if _, err := io.ReadFull(resp.Body, first); err != nil {
		t.Fatal(err)
	}
	close(resume)
	tail, err := io.ReadAll(resp.Body)
	if err != nil || resp.StatusCode != 206 || resp.ContentLength != int64(len(ts)) || !bytes.Equal(append(first, tail...), ts) {
		t.Fatalf("stream: status=%d length=%d err=%v", resp.StatusCode, resp.ContentLength, err)
	}
}

func TestModuleHLSTransformPlayback(t *testing.T) {
	ts := testTransportStream()
	for _, tc := range []struct {
		name, rule string
		media      []byte
	}{
		{"prefix", "pngPrefix", append(testWrappedPNG(nil, false), ts...)},
		{"compressed chunk", "pngChunk:roUd", testWrappedPNG(ts, true)},
		{"plain chunk", "pngChunk:roUd", testWrappedPNG(ts, false)},
	} {
		t.Run(tc.name, func(t *testing.T) {
			module, err := readModule(writeTestModule(t, `{"id":"wraptest","name":"test","runtime":"js","api":1,"adult":false,"hosts":["cdn.example"]}`, `
module.exports = {resolveMedia() {return {url:"https://cdn.example/master.png", mediaTransform:{playlist:"pngChunk:roUd",segment:"`+tc.rule+`"}};}};`))
			if err != nil {
				t.Fatal(err)
			}
			ctx := context.Background()
			media, err := module.provider(&moduleTestHost{}).ResolveMedia(ctx, Task{})
			if err != nil {
				t.Fatal(err)
			}
			playlist := testWrappedPNG([]byte("#EXTM3U\n#EXTINF:5,\nclip.jpg\n#EXT-X-ENDLIST\n"), true)
			reply := &preloadResponse{status: 200, header: http.Header{"Content-Type": {"image/png"}}, data: playlist, length: int64(len(playlist))}
			stream, err := newNativeStreamServer(reply.downloader())
			if err != nil {
				t.Fatal(err)
			}
			defer stream.server.Close()
			entry, token := stream.nativeOpen("wraptest", media)
			defer stream.nativeRelease(token)
			serve := func(method, address, r string) *httptest.ResponseRecorder {
				req := httptest.NewRequest(method, address, nil)
				if r != "" {
					req.Header.Set("Range", r)
				}
				w := httptest.NewRecorder()
				stream.nativeServe(w, req)
				return w
			}
			resp := serve("GET", entry, "bytes=0-")
			if !strings.HasSuffix(entry, ".m3u8") || resp.Code != 200 || !strings.HasPrefix(resp.Body.String(), "#EXTM3U\n") {
				t.Fatalf("entry=%s status=%d type=%s", filepath.Ext(entry), resp.Code, resp.Header().Get("Content-Type"))
			}
			url := strings.Split(resp.Body.String(), "\n")[2]
			reply.data, reply.length = tc.media, int64(len(tc.media))
			resp = serve("GET", url, "bytes=188-375")
			if resp.Code != 206 || resp.Header().Get("Content-Range") != "bytes 188-375/1504" || !bytes.Equal(resp.Body.Bytes(), ts[188:376]) || reply.lastRange != "" {
				t.Fatalf("unexpected range: %d %v upstream=%q", resp.Code, resp.Header(), reply.lastRange)
			}
			resp = serve("HEAD", url, "")
			if resp.Code != 200 || resp.Body.Len() != 0 || resp.Header().Get("Content-Length") != "1504" || resp.Header().Get("Content-Type") != "video/mp2t" {
				t.Fatalf("HEAD: %d %v", resp.Code, resp.Header())
			}
			resp = serve("GET", url, "")
			if !bytes.Equal(resp.Body.Bytes(), ts) {
				t.Fatalf("invalid segment %d bytes", resp.Body.Len())
			}
			if got := serve("GET", url, "bytes=1600-"); got.Code != 416 {
				t.Fatalf("invalid range: %d", got.Code)
			}
		})
	}
}
