package core

import (
	"bytes"
	"context"
	"io"
	"net/http"
	"net/http/httptest"
	"testing"
	"time"
)

type preloadResponse struct {
	status    int
	length    int64
	header    http.Header
	data      []byte
	read      int64
	closed    int
	lastRange string
}

type preloadBody struct {
	*bytes.Reader
	response *preloadResponse
}

func (body *preloadBody) Read(p []byte) (int, error) {
	n, err := body.Reader.Read(p)
	body.response.read += int64(n)
	return n, err
}

func (body *preloadBody) Close() error {
	body.response.closed++
	return nil
}

func (reply *preloadResponse) RoundTrip(request *http.Request) (*http.Response, error) {
	reply.lastRange = request.Header.Get("Range")
	return &http.Response{
		StatusCode: reply.status, Header: reply.header, Request: request,
		ContentLength: reply.length, Body: &preloadBody{bytes.NewReader(reply.data), reply},
	}, nil
}

func (reply *preloadResponse) downloader() *Downloader {
	return &Downloader{client: &http.Client{Transport: reply}}
}

func TestQueuePreloadDefersOnlyProgressiveMedia(t *testing.T) {
	for _, tc := range []struct {
		name, path, content string
		managed, deferred   bool
	}{
		{"queued MP4", "clip.mp4", "test MP4 data", true, true},
		{"regular MP4", "clip.mp4", "test MP4 data", false, false},
		{"queued HLS", "story.m3u8", "#EXTM3U\n#EXT-X-ENDLIST\n", true, false},
	} {
		t.Run(tc.name, func(t *testing.T) {
			body := []byte(tc.content)
			reply := &preloadResponse{status: http.StatusOK, length: int64(len(body)), data: body, header: make(http.Header)}
			reply.header.Set("Content-Type", "video/mp4")
			if tc.path == "story.m3u8" {
				reply.header.Set("Content-Type", "application/vnd.apple.mpegurl")
			}
			engine := &nativeEngine{downloader: reply.downloader()}
			ctx := context.Background()
			choice := nativePlaybackChoices(ProviderMedia{URL: "https://media.example/" + tc.path}, 0)
			plan, err := engine.nativeOpenPlayback(ctx, choice)
			if err != nil {
				t.Fatal(err)
			}
			t.Cleanup(func() { engine.nativeReleasePlayback(plan.Session); _ = engine.stream.server.Close() })
			next, err := engine.prepareNextStream(ctx, nativeInput{QueueManaged: tc.managed}, plan)
			if err != nil || next.URL != plan.URL || next.Session != plan.Session {
				t.Fatalf("preload changed plan: %v", err)
			}
			want := int64(len(body))
			if tc.deferred {
				want = 0
			}
			if next.PrefetchedBytes != want || reply.read != want {
				t.Fatalf("read %d, stored %d, want %d", reply.read, next.PrefetchedBytes, want)
			}
			if tc.deferred {
				recorder := httptest.NewRecorder()
				engine.stream.nativeServe(recorder, httptest.NewRequest(http.MethodGet, next.URL, nil))
				if recorder.Code != http.StatusOK || !bytes.Equal(recorder.Body.Bytes(), body) || reply.read != int64(len(body)) {
					t.Fatalf("first actual read returned %d, read %d bytes", recorder.Code, reply.read)
				}
			}
		})
	}
}

func TestQueueStartsAtRequestedRange(t *testing.T) {
	reply := &preloadResponse{
		status: http.StatusPartialContent,
		header: http.Header{"Content-Type": {"video/mp4"}, "Content-Range": {"bytes 8-11/12"}},
		data:   []byte("tail"),
		length: 4,
	}
	engine := &nativeEngine{downloader: reply.downloader()}
	choice := nativePlaybackChoices(ProviderMedia{URL: "https://media.example/clip.mp4"}, 0)
	ctx := context.Background()
	plan, err := engine.nativeOpenPlayback(ctx, choice)
	if err != nil {
		t.Fatal(err)
	}
	defer engine.stream.server.Close()
	defer engine.nativeReleasePlayback(plan.Session)
	next, err := engine.prepareNextStream(ctx, nativeInput{QueueManaged: true}, plan)
	if err != nil {
		t.Fatal(err)
	}
	request := httptest.NewRequest(http.MethodGet, next.URL, nil)
	request.Header.Set("Range", "bytes=8-11")
	recorder := httptest.NewRecorder()
	engine.stream.nativeServe(recorder, request)
	if reply.lastRange != "bytes=8-11" || reply.closed != 1 || reply.read != 4 {
		t.Fatalf("range %q, reads %d, closed %d", reply.lastRange, reply.read, reply.closed)
	}
	if recorder.Code != http.StatusPartialContent || recorder.Header().Get("Content-Range") != "bytes 8-11/12" || recorder.Body.String() != "tail" {
		t.Fatalf("invalid partial response: %d %q", recorder.Code, recorder.Body.String())
	}
}

func TestCancelledQueuePreloadReleasesPlan(t *testing.T) {
	engine := &nativeEngine{downloader: &Downloader{}}
	choice := nativePlaybackChoices(ProviderMedia{URL: "https://media.example/clip.mp4"}, 0)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	plan, err := engine.nativeOpenPlayback(ctx, choice)
	if err != nil {
		t.Fatal(err)
	}
	defer engine.stream.server.Close()
	cancel()
	if _, err = engine.prepareNextStream(ctx, nativeInput{QueueManaged: true}, plan); err != context.Canceled {
		t.Fatalf("unexpected cancellation result %v", err)
	}
	if len(engine.stream.sessions) != 0 || len(engine.playbacks) != 0 {
		t.Fatal("cancelled plan was retained")
	}
}

func TestDroppingQueuedEpisodeCancelsOnlyItsOwnRequest(t *testing.T) {
	ctx := context.Background()
	engine := &nativeEngine{downloader: &Downloader{client: &http.Client{}}}
	open := func(name string) nativePlan {
		t.Helper()
		choice := nativePlaybackChoices(ProviderMedia{URL: "https://media.example/" + name + ".mp4"}, 0)
		plan, err := engine.nativeOpenPlayback(ctx, choice)
		if err != nil {
			t.Fatal(err)
		}
		t.Cleanup(func() { engine.nativeReleasePlayback(plan.Session) })
		return plan
	}
	active := open("current")
	defer engine.stream.server.Close()
	next := open("next")
	requests := 0
	engine.downloader.client.Transport = roundTripFunc(func(req *http.Request) (*http.Response, error) {
		requests++
		if req.URL.Path == "/current.mp4" {
			return testHTTPResponse(req, http.StatusOK, map[string]string{"Content-Type": "video/mp4"}, "playing"), nil
		}
		engine.nativeReleasePlayback(next.Session)
		select {
		case <-req.Context().Done():
			return nil, req.Context().Err()
		case <-time.After(2 * time.Second):
			t.Fatal("discarded episode kept downloading")
			return nil, context.DeadlineExceeded
		}
	})
	queued, err := engine.prepareNextStream(ctx, nativeInput{QueueManaged: true}, next)
	if err != nil || requests != 0 {
		t.Fatalf("unexpected eager transfer: %d requests, %v", requests, err)
	}
	load := func(plan nativePlan) *httptest.ResponseRecorder {
		recorder := httptest.NewRecorder()
		engine.stream.nativeServe(recorder, httptest.NewRequest(http.MethodGet, plan.URL, nil))
		return recorder
	}
	if read := load(queued); read.Code < 400 {
		t.Fatalf("cancelled request returned %d", read.Code)
	}
	if stale := load(queued); stale.Code != http.StatusGone || requests != 1 {
		t.Fatalf("old URL returned %d, %d requests", stale.Code, requests)
	}
	if current := load(active); current.Code != http.StatusOK || current.Body.String() != "playing" {
		t.Fatalf("failed to continue current episode: %d %q", current.Code, current.Body.String())
	}
}

func (reply *preloadResponse) prefetch() func() (int64, nativeStreamAsset) {
	session := &nativeStreamSession{
		ctx: context.Background(), origin: "http://127.0.0.1:8000",
		assets: make(map[string]nativeStreamAsset),
	}
	stream := &nativeStreamServer{
		downloader: reply.downloader(), sessions: map[string]*nativeStreamSession{"token": session},
	}
	return func() (int64, nativeStreamAsset) {
		session.assets["entry"] = nativeStreamAsset{address: "https://example.test/clip.mp4", contentType: "video/mp4"}
		n := stream.nativePrefetch(session.ctx, "token", session.origin+"/token/entry", 0)
		return n, session.assets["entry"]
	}
}

func BenchmarkPreloadMedia(b *testing.B) {
	for _, tc := range []struct {
		name   string
		status int
		size   int
		want   int64
	}{
		{"Prefix", http.StatusPartialContent, nativePreloadMediaLimit, nativePreloadMediaLimit},
		{"RangeIgnored", http.StatusOK, 3 * nativePreloadMediaLimit, 0},
	} {
		b.Run(tc.name, func(b *testing.B) {
			reply := &preloadResponse{
				status: tc.status, length: int64(tc.size), data: make([]byte, tc.size),
				header: http.Header{"Content-Type": {"video/mp4"}},
			}
			if tc.status == http.StatusPartialContent {
				reply.header.Set("Content-Range", "bytes 0-1048575/3145728")
				reply.header.Set("ETag", `"media"`)
			}
			prefetch := reply.prefetch()
			for b.Loop() {
				if n, asset := prefetch(); n != tc.want || int64(len(asset.data)) != tc.want {
					b.Fatalf("received %d and stored %d, want %d", n, len(asset.data), tc.want)
				}
			}
			b.ReportMetric(float64(reply.read)/float64(b.N), "read-B/op")
		})
	}
}

func BenchmarkCoverResponse(b *testing.B) {
	data := make([]byte, 256<<10)
	copy(data, []byte{0xff, 0xd8, 0xff, 0xe0})
	reply := &preloadResponse{status: http.StatusOK, data: data, length: int64(len(data))}
	cache := &nativeCoverCache{downloader: reply.downloader()}
	for b.Loop() {
		got, err := cache.download(context.Background(), "", "https://example.test/cover.jpg", "")
		if err != nil || len(got) != len(data) {
			b.Fatalf("received %d bytes, err %v", len(got), err)
		}
	}
}

func TestPreloadStoresOnlyCompleteRanges(t *testing.T) {
	for _, tc := range []struct {
		name       string
		length     int64
		rangeValue string
		body       string
		want       int64
	}{
		{"prefix", 4, "bytes 0-3/10", "abcd", 4},
		{"chunked", -1, "bytes 0-3/10", "abcd", 4},
		{"truncated", 4, "bytes 0-3/10", "abc", 0},
		{"extra", -1, "bytes 0-3/10", "abcde", 0},
		{"offset", 4, "bytes 1-4/10", "bcde", 0},
		{"malformed", 4, "bytes 0-3/2", "abcd", 0},
	} {
		t.Run(tc.name, func(t *testing.T) {
			reply := &preloadResponse{
				status: http.StatusPartialContent, length: tc.length, data: []byte(tc.body),
				header: http.Header{"Content-Range": {tc.rangeValue}, "Etag": {`"media"`}},
			}
			got, asset := reply.prefetch()()
			if got != tc.want || int64(len(asset.data)) != tc.want || reply.closed != 1 {
				t.Fatalf("fetched %d, stored %d, closed %d times", got, len(asset.data), reply.closed)
			}
			if tc.want > 0 && (asset.total != 10 || !bytes.Equal(asset.data, reply.data)) {
				t.Fatalf("unexpected prefix %+v", asset)
			}
		})
	}
}

func TestPreloadSkipsUnusableBodies(t *testing.T) {
	for _, tc := range []struct {
		name       string
		status     int
		length     int64
		rangeValue string
		etag       string
	}{
		{"status", http.StatusNotFound, -1, "", ""},
		{"too large", http.StatusOK, nativePreloadMediaLimit + 1, "", ""},
		{"mismatched length", http.StatusPartialContent, 8, "bytes 0-3/10", `"media"`},
		{"no validator", http.StatusPartialContent, 4, "bytes 0-3/10", ""},
		{"weak validator", http.StatusPartialContent, 4, "bytes 0-3/10", `W/"media"`},
		{"oversized range", http.StatusPartialContent, -1, "bytes 0-1048576/1048577", ""},
	} {
		t.Run(tc.name, func(t *testing.T) {
			reply := &preloadResponse{
				status: tc.status, length: tc.length, data: []byte("abcd"),
				header: http.Header{"Content-Range": {tc.rangeValue}, "Etag": {tc.etag}},
			}
			got, asset := reply.prefetch()()
			if got != 0 || len(asset.data) != 0 || reply.read != 0 || reply.closed != 1 {
				t.Fatalf("read %d and stored %d, closed %d times", reply.read, len(asset.data), reply.closed)
			}
		})
	}
}

func TestPreloadAcceptsSmallFilesAndValidatedRanges(t *testing.T) {
	for _, tc := range []struct {
		status int
		length int64
		header http.Header
		total  int64
	}{
		{http.StatusOK, -1, nil, 4},
		{http.StatusOK, 4, nil, 4},
		{http.StatusPartialContent, 4, http.Header{"Content-Range": {"bytes 0-3/4"}}, 4},
		{http.StatusPartialContent, -1, http.Header{"Content-Range": {"bytes 0-3/8"}, "Last-Modified": {"Fri, 02 Jan 2026 12:00:00 GMT"}}, 8},
	} {
		reply := &preloadResponse{status: tc.status, length: tc.length, header: tc.header, data: []byte("abcd")}
		got, asset := reply.prefetch()()
		if got != 4 || asset.total != tc.total || string(asset.data) != "abcd" || reply.closed != 1 {
			t.Fatalf("bytes %d, total %d, data %q, closed %d", got, asset.total, asset.data, reply.closed)
		}
	}
}

func TestReadMediaBodyChecksLengthAndLimit(t *testing.T) {
	for _, length := range []int64{-1, 0, 4} {
		data, err := readMediaBody(bytes.NewReader([]byte("abcd")), length, 4)
		if err != nil || string(data) != "abcd" {
			t.Fatalf("got %q for length %d, err %v", data, length, err)
		}
	}
	for _, length := range []int64{-1, 0, 4, 5} {
		reader := bytes.NewReader([]byte("abcdef"))
		if data, err := readMediaBody(reader, length, 4); err == nil || data != nil || reader.Len() < 1 {
			t.Fatalf("oversized payload accepted for length %d", length)
		}
	}
	if _, err := readMediaBody(bytes.NewReader([]byte("abc")), 4, 4); err != io.ErrUnexpectedEOF {
		t.Fatalf("truncated payload error %v", err)
	}
}
