package core

import (
	"bytes"
	"context"
	"errors"
	"fmt"
	"io"
	"net"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"sync/atomic"
	"syscall"
	"testing"
	"time"
)

type replayProvider struct {
	registryTestProvider
	media ProviderMedia
	err   error
	calls int
	wait  func()
}

func (p *replayProvider) ResolveMedia(context.Context, Task) (ProviderMedia, error) {
	p.calls++
	if p.wait != nil {
		p.wait()
	}
	return p.media, p.err
}

func replayEngine(t *testing.T, address string) (*nativeEngine, *replayProvider, nativeInput) {
	t.Helper()
	e := videoTestEngine(t, t.TempDir())
	p := &replayProvider{media: ProviderMedia{URL: address, Quality: 1080}}
	p.descriptor = SourceDescriptor{ID: "hongguo"}
	providerRegistry.RLock()
	old, factory, revision := providerRegistry.descriptors["hongguo"], providerRegistry.factories["hongguo"], providerRegistry.revisions["hongguo"]
	providerRegistry.RUnlock()
	Replace(p.descriptor, func(Host) Provider { return p })
	t.Cleanup(func() {
		e.releasePlaybackScopes()
		Unregister("hongguo")
		if factory != nil {
			Register(old, factory)
		}
		providerRegistry.Lock()
		providerRegistry.revisions["hongguo"] = revision
		providerRegistry.Unlock()
	})
	return e, p, nativeInput{PlaybackScope: "player", Drama: LibraryDrama{ID: "hongguo:show"}, Chapter: Chapter{ID: "one"}, Quality: 1080, Index: 1}
}

func replayResolve(t *testing.T, e *nativeEngine, in nativeInput) nativePlan {
	t.Helper()
	plan, err := e.nativeResolve(context.Background(), in)
	if err != nil || plan.Offline != in.Offline || plan.Local || plan.Session == "" {
		t.Fatalf("offline=%v: %+v %v", in.Offline, plan, err)
	}
	return plan
}

func replayMiss(t *testing.T, e *nativeEngine, in nativeInput) {
	t.Helper()
	in.Offline = true
	if plan, err := e.nativeResolve(context.Background(), in); !errors.Is(err, errPlaybackNetwork) || plan.Session != "" {
		t.Fatalf("expected miss: %+v %v", plan, err)
	}
}

func TestPlaybackScopeSwitch(t *testing.T) {
	data := bytes.Repeat([]byte("123456"), 200000)
	var requests atomic.Int32
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		requests.Add(1)
		w.Header().Set("Content-Type", "video/mp4")
		http.ServeContent(w, r, "file.mp4", time.Time{}, bytes.NewReader(data))
	}))
	defer server.Close()
	e, p, in := replayEngine(t, server.URL+"/media")
	p.media.FileHash = "0123456789abcdef0123456789abcdef"
	p.media.FileSize = int64(len(data))
	one := replayResolve(t, e, in)
	videoTestGet(t, one.URL, "", 200, data)
	e.nativeReleasePlayback(one.Session)
	videoTestGet(t, one.URL, "", 410, nil)
	in.Chapter.ID = "two"
	two := replayResolve(t, e, in)
	videoTestGet(t, two.URL, "bytes=0-127", 206, data[:128])
	e.nativeReleasePlayback(two.Session)
	in.Chapter.ID = "one"
	in.Offline = true
	play := replayResolve(t, e, in)
	if play.URL == one.URL || play.Session == one.Session || play.Quality != 1080 {
		t.Fatal("stale route")
	}
	resp, err := http.Head(play.URL)
	if err != nil {
		t.Fatal(err)
	}
	resp.Body.Close()
	if resp.StatusCode != 200 || resp.ContentLength != int64(len(data)) {
		t.Fatal(resp.Header)
	}
	videoTestGet(t, play.URL, "bytes=-120", 206, data[len(data)-120:])
	videoTestGet(t, play.URL, "", 200, data)
	if p.calls != 2 || requests.Load() != 2 {
		t.Fatalf("resolve=%d upstream=%d", p.calls, requests.Load())
	}
	state := &e.stream.sessions[e.playbacks[play.Session].streamSession].video
	if state.disk.Load() != int64(len(data)+120) || state.network.Load() != 0 || e.playbackNetworkBlocked(play.Session) {
		t.Fatal("incorrect traffic or status")
	}
	in.Offline = false
	online := replayResolve(t, e, in)
	videoTestGet(t, online.URL, "bytes=0-7", 206, data[:8])
	if requests.Load() != 3 {
		t.Fatal("missed online version probe")
	}
	e.releasePlaybackScope(in.PlaybackScope)
	videoTestGet(t, play.URL, "", 410, nil)
	videoTestGet(t, online.URL, "", 410, nil)
	replayMiss(t, e, in)
	if len(e.playbackScopes)+len(e.playbacks)+len(e.stream.sessions) != 0 {
		t.Fatal("scope leaked")
	}
}

func TestPlaybackScopeGap(t *testing.T) {
	data := bytes.Repeat([]byte("123456"), 200)
	o := videoTestOrigin(t, data)
	e, _, in := replayEngine(t, o.address+"/media")
	plan := replayResolve(t, e, in)
	videoTestGet(t, plan.URL, "bytes=800-", 206, data[800:])
	replayMiss(t, e, in)
	videoTestGet(t, plan.URL, "bytes=0-499", 206, data[:500])
	e.nativeReleasePlayback(plan.Session)
	in.Offline = true
	play := replayResolve(t, e, in)
	resp, err := http.Get(play.URL)
	if err != nil {
		t.Fatal(err)
	}
	got, err := io.ReadAll(resp.Body)
	resp.Body.Close()
	if !errors.Is(err, io.ErrUnexpectedEOF) || !bytes.Equal(got, data[:500]) || resp.ContentLength != int64(len(data)) || !e.playbackNetworkBlocked(play.Session) {
		t.Fatalf("gap bytes=%d length=%d err=%v blocked=%v", len(got), resp.ContentLength, err, e.playbackNetworkBlocked(play.Session))
	}
	videoTestGet(t, play.URL, "bytes=500-599", 502, nil)
	if !e.playbackNetworkBlocked(play.Session) {
		t.Fatal("missing seek not reported")
	}
	videoTestGet(t, play.URL, "bytes=800-", 206, data[800:])
	if e.playbackNetworkBlocked(play.Session) || o.sent.Load() != 900 {
		t.Fatal("seek status or upstream")
	}
	v := e.stream.sessions[e.playbacks[play.Session].streamSession].video.replay
	if err := os.WriteFile(e.videoCache.index.byKey[v.key][0].path, []byte("corrupt"), 0600); err != nil {
		t.Fatal(err)
	}
	replayMiss(t, e, in)
}

func TestPlaybackScopeNetworkAndPermissions(t *testing.T) {
	data := []byte("1234567890abcdef")
	o := videoTestOrigin(t, data)
	e, p, in := replayEngine(t, o.address+"/media")
	plan := replayResolve(t, e, in)
	videoTestGet(t, plan.URL, "", 200, data)
	e.nativeReleasePlayback(plan.Session)
	for _, change := range []func(*nativeInput){
		func(i *nativeInput) { i.PlaybackScope = "other" }, func(i *nativeInput) { i.Drama.ID = "hongguo:other" }, func(i *nativeInput) { i.Chapter.ID = "" }, func(i *nativeInput) { i.Chapter.VIP = true }, func(i *nativeInput) { i.Quality = 720 },
	} {
		other := in
		change(&other)
		replayMiss(t, e, other)
	}
	p.err = &net.OpError{Op: "dial", Err: syscall.ENETUNREACH}
	cached, err := e.nativeResolve(context.Background(), in)
	if err != nil || !cached.Offline {
		t.Fatal(cached, err)
	}
	videoTestGet(t, cached.URL, "", 200, data)
	e.nativeReleasePlayback(cached.Session)
	in.Force = true
	replayMiss(t, e, in)
	in.Force = false
	other := in
	other.PlaybackScope = ""
	if _, err = e.nativeResolve(context.Background(), other); err != p.err {
		t.Fatal(err)
	}
	p.err = context.Canceled
	if _, err = e.nativeResolve(context.Background(), in); err != p.err {
		t.Fatal(err)
	}
	in.Offline = true
	e.nativeReleasePlayback(replayResolve(t, e, in).Session)
	in.Offline = false
	p.err = SourceLoginError("login")
	if _, err = e.nativeResolve(context.Background(), in); !errors.Is(err, ErrSourceLogin) {
		t.Fatal(err)
	}
	replayMiss(t, e, in)
	for _, err := range []error{context.Canceled, context.DeadlineExceeded, errors.New("HTTP 403"), &RequestBackoff{status: 429}, errVideoChanged, &net.DNSError{IsNotFound: true}, io.ErrUnexpectedEOF} {
		if playbackNetworkError(err) {
			t.Fatalf("false positive: %v", err)
		}
	}
	if !playbackNetworkError(&url.Error{Op: "Get", Err: context.DeadlineExceeded}) {
		t.Fatal("missed HTTP timeout")
	}
}

func TestPlaybackScopeInvalidation(t *testing.T) {
	data := []byte("0123456789abcdef")
	for _, reason := range []string{"clear", "disable", "incognito", "revision", "expired", "private", "credential", "denied", "version"} {
		t.Run(reason, func(t *testing.T) {
			o := videoTestOrigin(t, data)
			e, p, in := replayEngine(t, o.address+"/media")
			plan := replayResolve(t, e, in)
			videoTestGet(t, plan.URL, "", 200, data)
			e.nativeReleasePlayback(plan.Session)
			switch reason {
			case "clear":
				e.videoCache.clear()
			case "disable":
				e.videoCache.setLimit(0)
				e.videoCache.setLimit(512 << 20)
			case "incognito":
				e.syncIncognito("all", false)
				e.syncIncognito("off", false)
			case "revision":
				Replace(p.descriptor, func(Host) Provider { return p })
			case "expired":
				p.media.URL += "?expires=1"
				replayResolve(t, e, in)
			case "credential":
				p.media.Credentials = &MediaCredentials{}
				replayResolve(t, e, in)
			case "version":
				p.media.FileHash = "0123456789abcdef0123456789abcdef"
				p.media.FileSize = int64(len(data))
				replayResolve(t, e, in)
			case "private":
				p.media.URL = o.address + "/private"
				videoTestGet(t, replayResolve(t, e, in).URL, "", 200, data)
			case "denied":
				p.media.URL += "?sign=deny"
				denied := replayResolve(t, e, in)
				videoTestGet(t, denied.URL, "", 403, nil)
				if e.playbackNetworkBlocked(denied.Session) {
					t.Fatal("denial marked offline")
				}
			}
			replayMiss(t, e, in)
		})
	}
}

func TestPlaybackScopePreloadAndLRU(t *testing.T) {
	data := bytes.Repeat([]byte("1234567890abcdef"), 1<<17)
	o := videoTestOrigin(t, data)
	e, _, in := replayEngine(t, o.address+"/media.mp4")
	for i := range 9 {
		in.Chapter.ID = fmt.Sprint(i)
		plan, err := e.nativePreload(context.Background(), in)
		if err != nil || plan.PrefetchedBytes != 1<<20 {
			t.Fatal(plan, err)
		}
		e.nativeReleasePlayback(plan.Session)
	}
	in.Chapter.ID = "0"
	replayMiss(t, e, in)
	in.Offline = true
	in.Chapter.ID = "1"
	plan, err := e.nativePreload(context.Background(), in)
	if err != nil || !plan.Offline || plan.PrefetchedBytes != 0 {
		t.Fatal(plan, err)
	}
	videoTestGet(t, plan.URL, "bytes=0-99", 206, data[:100])
	if len(e.stream.sessions) != 1 || len(e.playbacks) != 1 || o.sent.Load() != 9<<20 {
		t.Fatal("leak or unexpected traffic")
	}
}

func TestPlaybackScopeTailMetadata(t *testing.T) {
	data := append(cencTestBox("ftyp", []byte("isom0000")), cencTestBox("mdat", make([]byte, 1024))...)
	tail := len(data)
	data = append(data, cencTestBox("moov", make([]byte, 128))...)
	o := videoTestOrigin(t, data)
	e, _, in := replayEngine(t, o.address+"/video.mp4")
	plan := replayResolve(t, e, in)
	videoTestGet(t, plan.URL, "bytes=0-127", 206, data[:128])
	replayMiss(t, e, in)
	videoTestGet(t, plan.URL, fmt.Sprintf("bytes=%d-", tail), 206, data[tail:])
	e.nativeReleasePlayback(plan.Session)
	in.Offline = true
	cached := replayResolve(t, e, in)
	videoTestGet(t, cached.URL, fmt.Sprintf("bytes=%d-", tail), 206, data[tail:])
}

func TestPlaybackScopeUpstreamDisconnect(t *testing.T) {
	data := bytes.Repeat([]byte("12345678"), 1024)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "video/mp4")
		w.Header().Set("Content-Length", fmt.Sprint(len(data)))
		w.Write(data[:4096])
	}))
	defer server.Close()
	e, _, in := replayEngine(t, server.URL+"/media")
	plan := replayResolve(t, e, in)
	resp, err := http.Get(plan.URL)
	if err != nil {
		t.Fatal(err)
	}
	got, err := io.ReadAll(resp.Body)
	resp.Body.Close()
	if !errors.Is(err, io.ErrUnexpectedEOF) || len(got) != 4096 || !e.playbackNetworkBlocked(plan.Session) {
		t.Fatalf("bytes=%d err=%v", len(got), err)
	}
	e.nativeReleasePlayback(plan.Session)
	if e.playbackNetworkBlocked(plan.Session) {
		t.Fatal("released status")
	}
	server.Close()
	plan = replayResolve(t, e, in)
	videoTestGet(t, plan.URL, "", 502, nil)
	if !e.playbackNetworkBlocked(plan.Session) {
		t.Fatal("dial failed without status")
	}
	replayMiss(t, e, in)
}

func TestPlaybackScopeDownloadPriority(t *testing.T) {
	e, p, in := replayEngine(t, "https://example.invalid/media")
	id := nativeDownloadID(in.Drama.ID, in.Index)
	e.downloads = &nativeDownloads{root: t.TempDir(), engine: e, jobs: map[string]*nativeDownloadRecord{id: {nativeDownloadJob: nativeDownloadJob{ID: id, Drama: in.Drama, Chapter: in.Chapter, Index: in.Index, State: "completed"}, Output: "video.mp4"}}}
	if err := os.WriteFile(e.downloads.outputFile("video.mp4"), []byte("media"), 0600); err != nil {
		t.Fatal(err)
	}
	in.Offline = true
	plan, err := e.nativeResolve(context.Background(), in)
	if err != nil || !plan.Local || plan.Offline || p.calls != 0 {
		t.Fatal(plan, err)
	}
	in.Force = true
	p.err = syscall.ENETUNREACH
	replayMiss(t, e, in)
	if p.calls != 1 {
		t.Fatal("force skipped resolve")
	}
}

func TestPlaybackScopeAccountChange(t *testing.T) {
	data := []byte("0123456789abcdef")
	o := videoTestOrigin(t, data)
	e, _, in := replayEngine(t, o.address+"/media")
	plan := replayResolve(t, e, in)
	videoTestGet(t, plan.URL, "", 200, data)
	e.releasePlaybackScopes()
	videoTestGet(t, plan.URL, "", 410, nil)
	replayMiss(t, e, in)
	next := replayResolve(t, e, in)
	replayMiss(t, e, in)
	videoTestGet(t, next.URL, "", 200, data)
	in.Offline = true
	replayResolve(t, e, in)
}

func TestPlaybackScopeLateResolve(t *testing.T) {
	e, p, in := replayEngine(t, "https://example.invalid/file.mp4")
	started, proceed := make(chan struct{}), make(chan struct{})
	p.wait = func() { close(started); <-proceed }
	done := make(chan error, 1)
	go func() { _, err := e.nativeResolve(context.Background(), in); done <- err }()
	<-started
	e.releasePlaybackScope(in.PlaybackScope)
	close(proceed)
	if err := <-done; !errors.Is(err, context.Canceled) || len(e.playbackScopes)+len(e.playbacks)+len(e.stream.sessions) != 0 {
		t.Fatal(err)
	}
	p.wait = nil
	if _, err := e.nativeResolve(context.Background(), in); !errors.Is(err, context.Canceled) || p.calls != 1 || len(e.playbackScopes) != 0 {
		t.Fatal("late resolve recreated a released scope", err)
	}
}
