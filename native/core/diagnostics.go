package core

import (
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"sync"
	"sync/atomic"
	"time"
)

const diagnosticLogBytes = 10 * 1024 * 1024

type diagnosticEvent struct {
	HTTPStatus   int       `json:"httpStatus,omitempty"`
	Client       string    `json:"client,omitempty"`
	Protocol     string    `json:"protocol,omitempty"`
	CFRay        string    `json:"cfRay,omitempty"`
	ResponseType string    `json:"responseType,omitempty"`
	Time         time.Time `json:"time"`
	Run          string    `json:"run,omitempty"`
	ID           string    `json:"id,omitempty"`
	Level        string    `json:"level"`
	Event        string    `json:"event"`
	Source       string    `json:"source,omitempty"`
	DramaID      string    `json:"dramaId,omitempty"`
	Host         string    `json:"host,omitempty"`
	Message      string    `json:"message"`
}

var diagnosticEpoch atomic.Uint64

type diagnosticLog struct {
	mu           sync.Mutex
	path         string
	limit        int64
	privacyEpoch uint64
	warningOnce  sync.Once
}

func newDiagnosticLog(directory string) *diagnosticLog {
	log := &diagnosticLog{path: filepath.Join(directory, "logs", "app.log"), limit: diagnosticLogBytes}
	if _, err := os.Stat(log.path + ".2"); err == nil {
		log.warn(log.locked(func() error { return removeDiagnosticFile(log.path + ".2") }))
	}
	return log
}

func (log *diagnosticLog) warn(err error) {
	if err != nil {
		log.warningOnce.Do(func() { fmt.Fprintln(os.Stderr, "诊断日志保存失败") })
	}
}

func (log *diagnosticLog) locked(work func() error) error {
	log.mu.Lock()
	defer log.mu.Unlock()
	dir := filepath.Dir(log.path)
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	return withDiagnosticLock(dir, work)
}

func removeDiagnosticFile(path string) error {
	err := os.Remove(path)
	if errors.Is(err, os.ErrNotExist) {
		return nil
	}
	return err
}

func (log *diagnosticLog) clear() error {
	return log.locked(func() error {
		stamp := strconv.FormatInt(time.Now().UnixMicro(), 10)
		return errors.Join(
			writeNativeCacheFile(filepath.Join(filepath.Dir(log.path), ".cleared"), []byte(stamp)),
			removeDiagnosticFile(log.path), removeDiagnosticFile(log.path+".1"), removeDiagnosticFile(log.path+".2"),
		)
	})
}

func (log *diagnosticLog) clearedAt() (int64, error) {
	data, err := readNativeCacheFile(filepath.Join(filepath.Dir(log.path), ".cleared"), 32)
	if errors.Is(err, os.ErrNotExist) {
		return 0, nil
	}
	if err != nil {
		return 0, err
	}
	return strconv.ParseInt(string(data), 10, 64)
}

func (log *diagnosticLog) write(event diagnosticEvent) error {
	return log.append(time.Now(), diagnosticEpoch.Load(), []diagnosticEvent{event})
}

func (log *diagnosticLog) append(started time.Time, epoch uint64, events []diagnosticEvent) error {
	if len(events) == 0 {
		return nil
	}
	return log.locked(func() error {
		cutoff, err := log.clearedAt()
		if err != nil || started.UnixMicro() <= cutoff || epoch < log.privacyEpoch {
			return err
		}
		var batch bytes.Buffer
		encoder := json.NewEncoder(&batch)
		for _, event := range events {
			if event.Time.IsZero() {
				event.Time = started
			}
			if event.Time.UnixMicro() <= cutoff {
				continue
			}
			if err := encoder.Encode(sanitizeDiagnostic(event)); err != nil {
				return err
			}
		}
		if batch.Len() == 0 {
			return nil
		}
		return log.appendLocked(batch.Bytes())
	})
}

func (log *diagnosticLog) appendLocked(data []byte) error {
	if int64(len(data)) > log.limit {
		return errors.New("诊断日志批次过大")
	}
	info, err := os.Stat(log.path)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if info != nil && info.Size()+int64(len(data)) > log.limit {
		backup := log.path + ".1"
		if err := removeDiagnosticFile(backup); err != nil {
			return err
		}
		if err := os.Rename(log.path, backup); err != nil {
			return err
		}
	}
	file, err := os.OpenFile(log.path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0600)
	if err != nil {
		return err
	}
	_, writeErr := file.Write(data)
	return errors.Join(writeErr, file.Close())
}

func (d *Downloader) handleDiagnostics(input nativeInput) error {
	if d == nil || d.diagnostics == nil {
		return errors.New("诊断日志不可用")
	}
	if input.Action == "clearDiagnostics" {
		if err := d.diagnostics.clear(); err != nil {
			return errors.New("诊断日志清空失败")
		}
		return nil
	}
	events := input.Diagnostics
	if input.Action == "recordVideoDiagnostic" {
		events = []diagnosticEvent{{Event: "video.decoder", Level: "info", Source: input.Source, Message: input.Message}}
	} else if events == nil {
		return errors.New("诊断日志格式无效")
	}
	mode := d.diagnosticMode(input.Incognito)
	if !d.allowDiagnosticInput(mode, input) {
		return nil
	}
	accepted := events[:0]
	for _, event := range events {
		if !d.allowDiagnostic(mode, event) {
			continue
		}
		if input.Action == "recordDiagnostics" && !validDiagnosticRecord(event) {
			return errors.New("诊断日志格式无效")
		}
		accepted = append(accepted, diagnosticEvent{Time: event.Time, Run: event.Run, ID: event.ID,
			Event: event.Event, Level: event.Level, Message: event.Message, Source: event.Source})
	}
	if err := d.diagnostics.append(input.started, input.privacyEpoch, accepted); err != nil {
		return errors.New("诊断日志保存失败")
	}
	return nil
}

func (d *Downloader) recordDiagnostic(event diagnosticEvent) {
	if d == nil || d.diagnostics == nil {
		return
	}
	epoch := diagnosticEpoch.Load()
	started := time.Now()
	if d.allowDiagnostic(d.diagnosticMode(""), event) {
		d.diagnostics.warn(d.diagnostics.append(started, epoch, []diagnosticEvent{event}))
	}
}
