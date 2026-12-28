package core

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
	"time"
)

func diagnosticTestEngine(t *testing.T, mode string) *Downloader {
	t.Helper()
	d := &Downloader{diagnostics: newDiagnosticLog(t.TempDir()), providers: map[string]Provider{
		"private1": &incognitoTestProvider{descriptor: SourceDescriptor{ID: "private1", Adult: true}},
		"public1":  &incognitoTestProvider{descriptor: SourceDescriptor{ID: "public1"}},
	}}
	d.setIncognitoMode(mode)
	nativeState.Lock()
	previous := nativeState.engine
	nativeState.engine = &nativeEngine{downloader: d}
	nativeState.Unlock()
	t.Cleanup(func() {
		nativeState.Lock()
		nativeState.engine = previous
		nativeState.Unlock()
	})
	return d
}

func diagnosticRequest(t *testing.T, raw string) {
	t.Helper()
	if result := NativeRequest(raw); result != `{"ok":true,"data":true}` {
		t.Fatalf("unexpected response: %s", result)
	}
}

func readDiagnosticEvents(t *testing.T, path string) []diagnosticEvent {
	t.Helper()
	data, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	if !bytes.HasSuffix(data, []byte("\n")) {
		t.Fatal("incomplete log line")
	}
	var events []diagnosticEvent
	for line := range bytes.Lines(data) {
		var event diagnosticEvent
		if err := json.Unmarshal(line, &event); err != nil {
			t.Fatal(err)
		}
		events = append(events, event)
	}
	return events
}

func TestDiagnosticBatchProtocol(t *testing.T) {
	d := diagnosticTestEngine(t, "off")
	diagnosticRequest(t, `{"action":"recordDiagnostics","diagnostics":[
		{"time":"2026-12-23T12:00:00.123456Z","level":"info","event":"app.start","run":"12345","id":"12345-1","message":"build=119"},
		{"time":"2026-12-22T00:00:00Z","level":"warning","event":"app.exit","run":"12344","id":"12345-2","message":"status=9"},
		{"time":"2026-12-23T12:00:01Z","level":"error","event":"download.job_failed","run":"bg12346","id":"bg12346-1","source":"public1","message":"failure","host":"injected.test","httpStatus":123}
	]}`)
	diagnosticRequest(t, `{"action":"recordVideoDiagnostic","source":"public1","message":"hwdec=auto"}`)
	d.recordDiagnostic(diagnosticEvent{Event: "module_load", Level: "warn", Message: "failed"})
	events := readDiagnosticEvents(t, d.diagnostics.path)
	if len(events) != 5 || events[0].Time.Format(time.RFC3339Nano) != "2026-12-23T12:00:00.123456Z" || events[0].ID != "12345-1" ||
		events[1].Time.Format(time.RFC3339) != "2026-12-22T00:00:00Z" || events[1].Run != "12344" || events[1].ID != "12345-2" ||
		events[2].Run != "bg12346" || events[2].ID != "bg12346-1" || events[2].Source != "public1" || events[2].Host != "" || events[2].HTTPStatus != 0 ||
		events[3].Event != "video.decoder" || events[3].Level != "info" || events[4].Run != "" || events[4].Level != "warning" {
		t.Fatalf("unexpected events: %+v", events)
	}
	for _, raw := range []string{`{"action":"recordDiagnostics"}`, `{"action":"recordDiagnostics","diagnostics":[{}]}`,
		`{"action":"recordDiagnostics","diagnostics":[{"time":"2026-12-23T12:00:01Z","level":"info","event":"app.start","run":"12345","id":"https://example.com"}]}`} {
		if !strings.Contains(NativeRequest(raw), `"ok":false`) {
			t.Fatal("invalid request accepted")
		}
	}
}

func TestDiagnosticRedaction(t *testing.T) {
	d := diagnosticTestEngine(t, "off")
	for _, message := range []string{
		`open https://name:SECRET@example.org/SECRET/file?x=SECRET#SECRET`, `file:///data/SECRET`, `content://SECRET/files`,
		`/Users/SECRET/a.mp4`, `open C:\Users\SECRET\a b`, `\\server\share\SECRET`, `path=../SECRET`,
		`Authorization: Basic SECRET`, `Cookie: user=SECRET; x=y`, `Set-Cookie: SECRET`, `Bearer SECRET`,
		`{"access_token":"SECRET"}`, `"decryptionKey": "SECRET"`, `password=SECRET`, `headers={"X-Test":"SECRET"}`,
		`query=SECRET`, `keyword: SECRET`, `搜索词：SECRET`, `剧名=SECRET`, `title="SECRET"`, `session=SECRET`,
	} {
		d.recordDiagnostic(diagnosticEvent{Event: "network.error", Source: "public1|SECRET", DramaID: "public1:SECRET", Host: "name:SECRET@domain.test", Message: message, ResponseType: "video/mp4; name=SECRET", CFRay: "token=SECRET", Client: "SECRET", Protocol: "SECRET"})
	}
	diagnosticRequest(t, `{"action":"recordVideoDiagnostic","message":"url=rtsp://SECRET/clip"}`)
	diagnosticRequest(t, `{"action":"recordDiagnostics","diagnostics":[{"event":"play.start","level":"info","time":"2026-01-01T00:00:00Z","run":"12345","id":"12345-1","message":"mpv\nuserToken: SECRET","source":"/SECRET"}]}`)
	data, err := os.ReadFile(d.diagnostics.path)
	if err != nil || bytes.Contains(data, []byte("SECRET")) || !bytes.Contains(data, []byte("video/mp4")) || !bytes.Contains(data, []byte("mpv")) {
		t.Fatalf("redaction: %v %s", err, data)
	}
}

func TestDiagnosticPrivacy(t *testing.T) {
	d := diagnosticTestEngine(t, "")
	const batch = `{"action":"recordDiagnostics","incognito":"off","diagnostics":[
		{"time":"2026-01-01T00:00:00Z","level":"info","event":"play.start","source":"private1|cat","run":"12345","id":"12345-1","message":"hidden"},
		{"time":"2026-01-01T00:00:00Z","level":"info","event":"play.start","source":"public1","dramaId":"private1:abc","run":"12345","id":"12345-2","message":"hidden"},
		{"time":"2026-01-01T00:00:00Z","level":"info","event":"play.start","run":"12345","id":"12345-3","message":"hidden"},
		{"time":"2026-01-01T00:00:00Z","level":"info","event":"play.start","source":"unknown1","run":"12345","id":"12345-4","message":"hidden"},
		{"time":"2026-01-01T00:00:00Z","level":"info","event":"play.start","source":"public1","run":"12345","id":"12345-5","message":"allowed"}
	]}`
	const video = `{"action":"recordVideoDiagnostic","source":"private1","message":"hidden","incognito":"off"}`
	d.recordDiagnostic(diagnosticEvent{Event: "stream.err", Message: "hidden"})
	diagnosticRequest(t, strings.Replace(batch, `"incognito":"off",`, "", 1))
	d.setIncognitoMode("all")
	diagnosticRequest(t, batch)
	diagnosticRequest(t, video)
	if _, err := os.Stat(d.diagnostics.path); !os.IsNotExist(err) || d.incognitoMode() != "all" {
		t.Fatalf("unknown or global privacy bypass: %v", err)
	}
	d.setIncognitoMode("adult")
	diagnosticRequest(t, batch)
	diagnosticRequest(t, video)
	diagnosticRequest(t, strings.Replace(batch, `"incognito":"off"`, `"incognito":"all"`, 1))
	diagnosticRequest(t, `{"action":"recordVideoDiagnostic","source":"public1","drama":{"id":"private1:abc"},"message":"hidden"}`)
	events := readDiagnosticEvents(t, d.diagnostics.path)
	if len(events) != 1 || events[0].Message != "allowed" || d.incognitoMode() != "adult" {
		t.Fatalf("source privacy bypass: %+v", events)
	}
	diagnosticRequest(t, `{"action":"clearDiagnostics","incognito":"off"}`)
	if d.incognitoMode() != "adult" {
		t.Fatal("clear changed privacy")
	}
}

func TestDiagnosticClearRejectsStaleEvents(t *testing.T) {
	d := diagnosticTestEngine(t, "off")
	log := d.diagnostics
	other := newDiagnosticLog(filepath.Dir(filepath.Dir(log.path)))
	for _, path := range []string{log.path, log.path + ".1", log.path + ".2"} {
		writeDataFile(t, path)
	}
	started := time.Now().Add(-time.Minute)
	diagnosticRequest(t, `{"action":"clearDiagnostics"}`)
	diagnosticRequest(t, `{"action":"clearDiagnostics"}`)
	if err := other.append(started, diagnosticEpoch.Load(), []diagnosticEvent{{Event: "stream.err", Time: time.Now().Add(time.Hour)}}); err != nil {
		t.Fatal(err)
	}
	for _, path := range []string{log.path, log.path + ".1", log.path + ".2"} {
		if _, err := os.Stat(path); !os.IsNotExist(err) {
			t.Fatalf("stale log: %s %v", path, err)
		}
	}
	stamp := time.Now().Add(time.Second)
	if err := other.append(stamp, diagnosticEpoch.Load(), []diagnosticEvent{{Event: "app.exit", Time: started}, {Event: "app.start", Time: stamp}}); err != nil {
		t.Fatal(err)
	}
	events := readDiagnosticEvents(t, log.path)
	if len(events) != 1 || events[0].Event != "app.start" {
		t.Fatalf("stale batch: %+v", events)
	}
}

type pausedDiagnosticProvider struct {
	Provider
	checking chan struct{}
	resume   chan struct{}
}

func (p *pausedDiagnosticProvider) Descriptor() SourceDescriptor {
	close(p.checking)
	<-p.resume
	return SourceDescriptor{ID: "paused"}
}

func TestDiagnosticInFlight(t *testing.T) {
	for _, action := range []string{"clear", "privacy"} {
		t.Run(action, func(t *testing.T) {
			d := diagnosticTestEngine(t, "adult")
			p := &pausedDiagnosticProvider{checking: make(chan struct{}), resume: make(chan struct{})}
			d.providers["paused"] = p
			done := make(chan string, 1)
			go func() {
				done <- NativeRequest(`{"action":"recordDiagnostics","diagnostics":[{"time":"2099-01-01T00:00:00Z","level":"info","event":"play.start","run":"12345","id":"12345-1","source":"paused","message":"stale"}]}`)
			}()
			select {
			case <-p.checking:
			case result := <-done:
				t.Fatalf("source not checked: %s", result)
			}
			if action == "clear" {
				diagnosticRequest(t, `{"action":"clearDiagnostics"}`)
			} else {
				d.setIncognitoMode("all")
				d.setIncognitoMode("adult")
			}
			close(p.resume)
			if result := <-done; result != `{"ok":true,"data":true}` {
				t.Fatal(result)
			}
			if _, err := os.Stat(d.diagnostics.path); !os.IsNotExist(err) {
				t.Fatalf("stale event persisted: %v", err)
			}
		})
	}
}

func TestDiagnosticConcurrentRotation(t *testing.T) {
	log := newDiagnosticLog(t.TempDir())
	log.limit = 1024
	var wg sync.WaitGroup
	for worker := range 8 {
		wg.Go(func() {
			for i := range 20 {
				if err := log.write(diagnosticEvent{Event: "play.test", Message: fmt.Sprintf("%d-%d", worker, i)}); err != nil {
					t.Error(err)
					return
				}
			}
		})
	}
	wg.Wait()
	for _, path := range []string{log.path, log.path + ".1"} {
		info, err := os.Stat(path)
		if err != nil || info.Size() > log.limit || len(readDiagnosticEvents(t, path)) == 0 {
			t.Fatalf("bad rotation: %v %v", info, err)
		}
	}
}

func TestDiagnosticWriteFailure(t *testing.T) {
	d := diagnosticTestEngine(t, "off")
	writeDataFile(t, filepath.Dir(d.diagnostics.path))
	for _, raw := range []string{`{"action":"recordVideoDiagnostic","message":"test"}`, `{"action":"clearDiagnostics"}`} {
		if result := NativeRequest(raw); !strings.Contains(result, `"ok":false`) || strings.Contains(result, "TestDiagnosticWriteFailure") {
			t.Fatal(result)
		}
	}
}

func TestDiagnosticRecover(t *testing.T) {
	d := diagnosticTestEngine(t, "off")
	const request = `{"action":"downloadDirectory","query":"SECRET","message":"SECRET","token":"SECRET"}`
	for _, mode := range []string{"off", "all", "adult"} {
		d.setIncognitoMode(mode)
		if result := NativeRequest(request); result != `{"ok":false,"error":"本地核心处理失败，请重试"}` {
			t.Fatal(result)
		}
	}
	events := readDiagnosticEvents(t, d.diagnostics.path)
	if len(events) != 1 || events[0].Event != "core.panic" || !strings.Contains(events[0].Message, "action=downloadDirectory") ||
		!strings.Contains(events[0].Message, "core.nativeDispatch:") || strings.ContainsAny(events[0].Message, `/\\`) || strings.Contains(events[0].Message, "SECRET") {
		t.Fatalf("bad panic event: %+v", events)
	}
}

func TestDiagnosticLogKeepsTwoFiles(t *testing.T) {
	directory := t.TempDir()
	logDir := filepath.Join(directory, "logs")
	if err := os.Mkdir(logDir, 0700); err != nil {
		t.Fatal(err)
	}
	legacy := filepath.Join(logDir, "app.log.2")
	if err := os.WriteFile(legacy, []byte("legacy"), 0600); err != nil {
		t.Fatal(err)
	}

	log := newDiagnosticLog(directory)
	if _, err := os.Stat(legacy); !errors.Is(err, os.ErrNotExist) {
		t.Fatalf("legacy backup still exists or could not be checked: %v", err)
	}
	event := diagnosticEvent{Event: "video.decoder", Message: "hwdec=videotoolbox"}
	if err := log.write(event); err != nil {
		t.Fatal(err)
	}
	for range 2 {
		if err := os.Truncate(log.path, 10*1024*1024); err != nil {
			t.Fatal(err)
		}
		if err := log.write(event); err != nil {
			t.Fatal(err)
		}
	}
	files, err := os.ReadDir(logDir)
	if err != nil {
		t.Fatal(err)
	}
	if len(files) != 2 || files[0].Name() != "app.log" || files[1].Name() != "app.log.1" {
		t.Fatalf("unexpected diagnostic files: %v", files)
	}
	for _, file := range files {
		info, err := file.Info()
		if err != nil {
			t.Fatal(err)
		}
		if info.Size() > 10*1024*1024 {
			t.Errorf("%s exceeds 10 MiB: %d bytes", file.Name(), info.Size())
		}
	}
}
