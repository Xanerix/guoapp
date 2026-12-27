package core

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"regexp"
	"time"
)

var probeEndpoint = regexp.MustCompile("^http://127[.]0[.]0[.]1:[0-9]{1,5}/proxy/(short|a|b)[.]mp4$")
var probeEngine = nativeEngine{downloader: &Downloader{client: &http.Client{
	Transport:     &http.Transport{},
	CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse },
	Timeout:       10 * time.Second,
}}}

func PlaybackProbeRequest(raw string) string {
	var input nativeInput
	if err := json.Unmarshal([]byte(raw), &input); err != nil {
		return `{"ok":false,"error":"invalid probe request"}`
	}
	data, err := servePlaybackProbe(input)
	envelope := nativeEnvelope{OK: err == nil, Data: data}
	if err != nil {
		envelope.Error = err.Error()
	}
	body, _ := json.Marshal(envelope)
	return string(body)
}

func servePlaybackProbe(input nativeInput) (any, error) {
	engine := &probeEngine
	ctx := context.Background()
	var finish func()
	var err error
	switch input.Action {
	case "cancelRead":
		engine.cancelRead(input)
		return true, nil
	case "cancelPlayback":
		engine.nativeCancelPlayback(input.Sequence)
		return true, nil
	case "release":
		engine.nativeReleasePlayback(input.Session)
		return true, nil
	case "resolve":
		ctx, finish, err = engine.nativeBeginPlayback(ctx, input.Sequence)
	case "preload":
		ctx, finish, err = engine.beginRead(ctx, input)
	default:
		return nil, errors.New("unsupported probe request")
	}
	if err != nil {
		return nil, err
	}
	defer finish()
	if input.Action == "preload" {
		ctx = context.WithValue(ctx, BackgroundCatalogKey{}, true)
		ctx = context.WithValue(ctx, nativePreloadKey{}, true)
	}
	if !probeEndpoint.MatchString(input.URL) {
		return nil, errors.New("invalid test address")
	}
	select {
	case <-ctx.Done():
		return nil, ctx.Err()
	case <-time.After(160 * time.Millisecond):
	}
	choice := nativePlaybackChoices(ProviderMedia{URL: input.URL}, input.Quality)
	plan, err := engine.nativeOpenPlayback(ctx, choice)
	if err != nil || input.Action != "preload" {
		return plan, err
	}
	return engine.prepareNextStream(ctx, input, plan)
}
