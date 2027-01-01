package core

import (
	"bytes"
	"context"
	"errors"
	"net"
	"net/url"
	"slices"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"
)

var errPlaybackNetwork = errors.New("网络不可用，当前播放位置暂无可用缓存")

func playbackNetworkError(err error) bool {
	var backoff *RequestBackoff
	if err == nil || errors.Is(err, context.Canceled) || errors.Is(err, ErrSourceLogin) || errors.Is(err, ErrSourceUnavailable) || errors.As(err, &backoff) {
		return false
	}
	var dns *net.DNSError
	if errors.As(err, &dns) {
		return !dns.IsNotFound && (dns.IsTemporary || dns.IsTimeout || dns.Unwrap() != nil && playbackNetworkError(dns.Unwrap()))
	}
	var op *net.OpError
	var remote *url.Error
	return errors.Is(err, errPlaybackNetwork) || errors.Is(err, syscall.ENETUNREACH) || errors.Is(err, syscall.EHOSTUNREACH) ||
		errors.Is(err, syscall.ENETDOWN) || errors.Is(err, syscall.ECONNRESET) || errors.Is(err, syscall.ETIMEDOUT) ||
		errors.As(err, &op) && (op.Op == "dial" || op.Timeout()) || errors.As(err, &remote) && remote.Timeout()
}

type playbackScope struct {
	id      string
	mu      sync.Mutex
	closed  bool
	records []*playbackRecord
}

type playbackRecord struct {
	choice        nativePlaybackChoice
	gen, revision uint64
	until         time.Time
	key           string
	version       videoVersion
}

func playbackSourceRevision() uint64 {
	providerRegistry.RLock()
	defer providerRegistry.RUnlock()
	return providerRegistry.revisions["hongguo"]
}

func (engine *nativeEngine) playbackScope(id string, create bool) *playbackScope {
	if id == "" || len(id) > 128 {
		return nil
	}
	engine.mu.Lock()
	defer engine.mu.Unlock()
	s := engine.playbackScopes[id]
	if s == nil && create {
		if slices.Contains(engine.releasedScopes, id) {
			return nil
		}
		if engine.playbackScopes == nil {
			engine.playbackScopes = make(map[string]*playbackScope)
		}
		s = &playbackScope{id: id}
		engine.playbackScopes[id] = s
	}
	return s
}

func (engine *nativeEngine) releasePlaybackScopes() {
	engine.mu.Lock()
	var ids []string
	for id := range engine.playbackScopes {
		ids = append(ids, id)
	}
	engine.mu.Unlock()
	for _, id := range ids {
		engine.closePlaybackScope(id, false)
	}
}

func (engine *nativeEngine) releasePlaybackScope(id string) {
	engine.closePlaybackScope(id, true)
}

func (engine *nativeEngine) closePlaybackScope(id string, retired bool) {
	if id == "" || len(id) > 128 {
		return
	}
	engine.mu.Lock()
	if retired && !slices.Contains(engine.releasedScopes, id) {
		if len(engine.releasedScopes) == 128 {
			engine.releasedScopes = slices.Delete(engine.releasedScopes, 0, 1)
		}
		engine.releasedScopes = append(engine.releasedScopes, id)
	}
	s := engine.playbackScopes[id]
	if s == nil {
		engine.mu.Unlock()
		return
	}
	delete(engine.playbackScopes, id)
	s.mu.Lock()
	s.closed, s.records = true, nil
	s.mu.Unlock()
	var tokens []string
	for session, choice := range engine.playbacks {
		if choice.scope == s {
			delete(engine.playbacks, session)
			tokens = append(tokens, choice.streamSession)
		}
	}
	stream := engine.stream
	engine.mu.Unlock()
	for _, token := range tokens {
		stream.nativeRelease(token)
	}
}

func (s *playbackScope) active() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return !s.closed
}

func (s *playbackScope) forget(episode string, quality int) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.records = slices.DeleteFunc(s.records, func(r *playbackRecord) bool {
		return r.choice.episode == episode && (quality < 0 || quality == r.choice.media[0].Quality)
	})
}

func (s *playbackScope) save(record *playbackRecord) {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.closed || !time.Now().Before(record.until) {
		return
	}
	for i, old := range s.records {
		if old.choice.episode == record.choice.episode && old.choice.media[0].Quality == record.choice.media[0].Quality {
			if old.choice.created.After(record.choice.created) {
				return
			}
			s.records = slices.Delete(s.records, i, i+1)
			break
		}
	}
	if len(s.records) == 8 {
		s.records = slices.Delete(s.records, 0, 1)
	}
	s.records = append(s.records, record)
}

func (s *playbackScope) find(episode string, quality int) *playbackRecord {
	s.mu.Lock()
	defer s.mu.Unlock()
	for i := len(s.records) - 1; i >= 0; i-- {
		r := s.records[i]
		if r.choice.episode == episode && (quality <= 0 || quality == r.choice.media[0].Quality) {
			copy(s.records[i:], s.records[i+1:])
			s.records[len(s.records)-1] = r
			return r
		}
	}
	return nil
}

func playbackExpiry(raw string, until time.Time) time.Time {
	u, err := url.Parse(raw)
	if err != nil || u.User != nil || strings.HasSuffix(strings.ToLower(u.Path), ".m3u8") {
		return time.Time{}
	}
	query, err := url.ParseQuery(u.RawQuery)
	if err != nil {
		return time.Time{}
	}
	for name, values := range query {
		switch strings.ToLower(name) {
		case "expire", "expires", "x-expires":
			for _, value := range values {
				n, err := strconv.ParseInt(value, 10, 64)
				if err != nil || n <= 0 {
					return time.Time{}
				}
				deadline := time.Unix(n, 0)
				if n >= 1e12 {
					deadline = time.UnixMilli(n)
				}
				if deadline.Before(until) {
					until = deadline
				}
			}
		}
	}
	return until
}

func (s *videoSession) bindPlayback(choice nativePlaybackChoice, media ProviderMedia) {
	s.replay = choice.replay
	s.trackPlayback = choice.scope != nil && choice.source == "hongguo" && media.Playlist == "" && media.MediaTransform == (MediaTransform{}) && len(media.HLSKey) == 0
	if choice.scope == nil || choice.replay != nil || choice.episode == "" {
		return
	}
	until := playbackExpiry(media.URL, choice.created.Add(12*time.Hour))
	if choice.generation != s.gen || choice.revision != playbackSourceRevision() {
		return
	}
	if choice.restricted || s.cache == nil || !s.trackPlayback || !time.Now().Before(until) {
		choice.scope.forget(choice.episode, media.Quality)
		return
	}
	choice.media, choice.index = []ProviderMedia{media}, 0
	s.candidate = &playbackRecord{choice: choice, gen: s.gen, revision: choice.revision, until: until}
	if previous := choice.scope.find(choice.episode, media.Quality); previous != nil {
		old := previous.choice.media[0]
		if old.FileHash != media.FileHash || old.FileSize != media.FileSize || old.Referer != media.Referer || !bytes.Equal(old.CENCKey, media.CENCKey) {
			choice.scope.forget(choice.episode, media.Quality)
		}
	}
}

func (s *videoSession) rejectReplay() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if r := s.candidate; r != nil {
		r.choice.scope.forget(r.choice.episode, r.choice.media[0].Quality)
		s.candidate = nil
	}
}

func (r *playbackRecord) valid(d *Downloader, cache *videoCache) bool {
	if cache == nil || r.gen != cache.generation() || !time.Now().Before(r.until) || r.revision != playbackSourceRevision() || !nativeSourceAvailable("hongguo") || d.isIncognito("hongguo") {
		return false
	}
	u, err := url.Parse(r.choice.media[0].URL)
	if err != nil || u.User != nil || d.mediaAuthorizer(u) != nil {
		return false
	}
	s := r.choice.scope
	s.mu.Lock()
	defer s.mu.Unlock()
	return !s.closed && slices.ContainsFunc(s.records, func(current *playbackRecord) bool {
		return current == r || current.key == r.key && current.version.sameVersion(r.version) && bytes.Equal(current.choice.media[0].CENCKey, r.choice.media[0].CENCKey)
	})
}

func (engine *nativeEngine) replayPlayback(ctx context.Context, scope *playbackScope, input nativeInput, episode string) (nativePlan, error) {
	if scope == nil || episode == "" || input.Chapter.VIP || input.Drama.VIP != nil && *input.Drama.VIP {
		return nativePlan{}, errPlaybackNetwork
	}
	r := scope.find(episode, input.Quality)
	if r == nil || !r.valid(engine.downloader, engine.videoCache) || !r.startAvailable(ctx, engine.videoCache) {
		if err := ctx.Err(); err != nil {
			return nativePlan{}, err
		}
		return nativePlan{}, errPlaybackNetwork
	}
	choice := r.choice
	choice.replay = r
	return engine.nativeOpenPlayback(ctx, choice)
}

func (engine *nativeEngine) playbackNetworkBlocked(session string) bool {
	engine.mu.Lock()
	choice, found := engine.playbacks[session]
	stream := engine.stream
	engine.mu.Unlock()
	if !found || stream == nil || choice.source != "hongguo" {
		return false
	}
	stream.mu.Lock()
	defer stream.mu.Unlock()
	active := stream.sessions[choice.streamSession]
	return active != nil && active.ctx.Err() == nil && time.Now().UnixMilli() < active.video.blockedUntil.Load()
}
