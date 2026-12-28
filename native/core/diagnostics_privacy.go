package core

import (
	"fmt"
	"mime"
	"regexp"
	"runtime"
	"strings"
)

var (
	diagnosticName     = regexp.MustCompile(`^[a-z][a-z0-9_-]*(?:\.[a-z][a-z0-9_-]*)*$`)
	diagnosticRun      = regexp.MustCompile(`^(?:bg)?[0-9]{1,20}$`)
	diagnosticID       = regexp.MustCompile(`^(?:bg)?[0-9]{1,20}-[0-9]{1,20}$`)
	diagnosticHost     = regexp.MustCompile(`^[a-zA-Z0-9.:-]{1,253}$`)
	diagnosticProtocol = regexp.MustCompile(`^HTTP/[0-9.]{1,8}$`)
	diagnosticRay      = regexp.MustCompile(`^[0-9a-fA-F]{8,32}(?:-[A-Z]{3})?$`)
	diagnosticURL      = regexp.MustCompile(`(?i)[a-z][a-z0-9+.-]*://[^\s<>"']+`)
	diagnosticSecret   = regexp.MustCompile(`(?i)(?:\b(?:authorization|proxy-authorization|set-cookie|cookie|[\w-]*token|password|passwd|secret|[\w-]*key|session(?:[_-]?id)?|signature|query|keyword|search|title|headers|username|credentials?|drama[_-]?(?:title|id)|search[_-]?(?:query|text|term))|搜索词|搜索内容|搜索|密码|标题|剧名)["']?\s*[:=：]\s*[^\r\n]*|\b(?:bearer|basic)\s+\S+`)
	diagnosticPath     = regexp.MustCompile(`(?:[a-zA-Z]:[\\/]|\\\\|(?:^|[\s'"(=:：])(?:\.{0,2}|~)/)[^'"\r\n]*`)
	diagnosticControl  = regexp.MustCompile(`[\x00-\x1f\x7f]+`)
	diagnosticAction   = regexp.MustCompile(`^[a-z][a-zA-Z0-9]{0,47}$`)
)

func validDiagnosticRecord(e diagnosticEvent) bool {
	return !e.Time.IsZero() && diagnosticRun.MatchString(e.Run) && diagnosticID.MatchString(e.ID) &&
		len(e.Event) <= 80 && diagnosticName.MatchString(e.Event) && strings.Contains(e.Event, ".") &&
		(e.Level == "info" || e.Level == "warning" || e.Level == "error")
}

func sanitizeDiagnostic(e diagnosticEvent) diagnosticEvent {
	e.Time = e.Time.UTC()
	switch e.Level {
	case "info", "warning":
	case "warn":
		e.Level = "warning"
	default:
		e.Level = "error"
	}
	if len(e.Event) > 80 || !diagnosticName.MatchString(e.Event) {
		e.Event = "core.log"
	}
	if !diagnosticRun.MatchString(e.Run) {
		e.Run = ""
	}
	if !diagnosticID.MatchString(e.ID) {
		e.ID = ""
	}
	e.DramaID = ""
	e.Source = nativeBaseSource(e.Source)
	if !moduleIDPattern.MatchString(e.Source) {
		e.Source = ""
	}
	if !diagnosticHost.MatchString(e.Host) {
		e.Host = ""
	}
	if !diagnosticProtocol.MatchString(e.Protocol) {
		e.Protocol = ""
	}
	if !diagnosticRay.MatchString(e.CFRay) {
		e.CFRay = ""
	}
	if e.Client != huangguoBrowserProfile {
		e.Client = ""
	}
	if e.ResponseType != "" {
		e.ResponseType, _, _ = mime.ParseMediaType(e.ResponseType)
		if !strings.Contains(e.ResponseType, "/") {
			e.ResponseType = ""
		}
	}
	message := diagnosticURL.ReplaceAllString(redactErrorString(Truncate(e.Message, 8192)), "[地址]")
	message = diagnosticSecret.ReplaceAllString(message, "[已隐藏]")
	message = diagnosticPath.ReplaceAllString(message, "[路径]")
	e.Message = Truncate(diagnosticControl.ReplaceAllString(message, " "), 4096)
	return e
}

func (d *Downloader) diagnosticMode(request string) string {
	current, _ := d.incognito.Load().(string)
	if current == "all" || request == "all" || request != "" && !validIncognitoMode(request) {
		return "all"
	}
	if current == "adult" || request == "adult" {
		return "adult"
	}
	if current == "off" || request == "off" {
		return "off"
	}
	return "all"
}

func (d *Downloader) diagnosticSourceAllowed(source string) bool {
	provider, ok := d.provider(nativeBaseSource(source))
	return ok && !provider.Descriptor().Adult
}

func (d *Downloader) allowDiagnosticInput(mode string, input nativeInput) bool {
	if mode != "adult" {
		return mode == "off"
	}
	for _, source := range []string{input.Source, input.Drama.Source, input.Chapter.Source} {
		if source != "" && !d.diagnosticSourceAllowed(source) {
			return false
		}
	}
	return input.Drama.ID == "" || d.diagnosticSourceAllowed(nativeDramaSource(input.Drama.ID))
}

func (d *Downloader) allowDiagnostic(mode string, e diagnosticEvent) bool {
	if mode != "adult" {
		return mode == "off"
	}
	if e.DramaID != "" && !d.diagnosticSourceAllowed(nativeDramaSource(e.DramaID)) {
		return false
	}
	if e.Source != "" {
		return d.diagnosticSourceAllowed(e.Source)
	}
	return e.DramaID != "" || e.Event == "app.start" || e.Event == "app.exit"
}

func recordNativePanic(input nativeInput) {
	defer func() { recover() }()
	if !diagnosticAction.MatchString(input.Action) {
		return
	}
	switch input.Action {
	case "recordVideoDiagnostic", "recordDiagnostics", "clearDiagnostics":
		return
	}
	nativeState.Lock()
	engine := nativeState.engine
	nativeState.Unlock()
	if engine == nil || engine.downloader == nil || engine.downloader.diagnostics == nil {
		return
	}
	d := engine.downloader
	mode := d.diagnosticMode(input.Incognito)
	event := diagnosticEvent{Event: "core.panic", Source: FirstNonEmpty(input.Source, input.Drama.Source), DramaID: input.Drama.ID}
	if !d.allowDiagnosticInput(mode, input) || !d.allowDiagnostic(mode, event) {
		return
	}
	var pcs [12]uintptr
	frames := runtime.CallersFrames(pcs[:runtime.Callers(3, pcs[:])])
	var message strings.Builder
	message.WriteString("action=" + input.Action)
	for {
		frame, more := frames.Next()
		if frame.Function != "" {
			name := frame.Function[strings.LastIndexByte(frame.Function, '/')+1:]
			fmt.Fprintf(&message, " %s:%d", name, frame.Line)
		}
		if !more {
			break
		}
	}
	event.Message = message.String()
	d.diagnostics.warn(d.diagnostics.append(input.started, input.privacyEpoch, []diagnosticEvent{event}))
}
