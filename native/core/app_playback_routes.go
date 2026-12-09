package core

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"errors"
	"os"
	"sort"
	"strings"
	"time"
)

type nativePlaybackChoice struct {
	source        string
	danmakuID     string
	danmakuFile   string
	danmakuSource string
	danmakuSeries string
	danmakuVideo  string
	media         []ProviderMedia
	index         int
	qualities     []int
	streamSession string
	created       time.Time
}

func nativePlaybackChoices(media ProviderMedia, quality int) nativePlaybackChoice {
	choice := nativePlaybackChoice{qualities: []int{}}
	seen := map[string]bool{}
	qualities := map[int]bool{}
	for _, option := range append([]ProviderMedia{media}, media.Variants...) {
		if !IsProviderHTTPMediaURL(option.URL) {
			continue
		}
		identity := option.URL + "\x00" + option.Referer + "\x00" + hex.EncodeToString(option.CENCKey) + "\x00" + hex.EncodeToString(option.HLSKey)
		if seen[identity] {
			continue
		}
		seen[identity] = true
		option.Variants = nil
		choice.media = append(choice.media, option)
		if option.Quality > 0 {
			qualities[option.Quality] = true
		}
	}
	sort.SliceStable(choice.media, func(i, j int) bool { return choice.media[i].Quality > choice.media[j].Quality })
	for value := range qualities {
		choice.qualities = append(choice.qualities, value)
	}
	sort.Sort(sort.Reverse(sort.IntSlice(choice.qualities)))
	if quality > 0 && qualities[quality] {
		filtered := make([]ProviderMedia, 0, len(choice.media))
		for _, option := range choice.media {
			if option.Quality == quality {
				filtered = append(filtered, option)
			}
		}
		choice.media = filtered
	}
	return choice
}

func (engine *nativeEngine) streamServer() (*nativeStreamServer, error) {
	engine.mu.Lock()
	defer engine.mu.Unlock()
	if engine.stream == nil {
		stream, err := newNativeStreamServer(engine.downloader)
		if err != nil {
			return nil, err
		}
		engine.stream = stream
	}
	return engine.stream, nil
}

func (engine *nativeEngine) nativeOpenPlayback(ctx context.Context, choice nativePlaybackChoice) (nativePlan, error) {
	if err := ctx.Err(); err != nil {
		return nativePlan{}, err
	}
	if choice.index < 0 || choice.index >= len(choice.media) {
		return nativePlan{}, errors.New("该集没有其他可用的播放线路")
	}
	media := choice.media[choice.index]
	if !IsProviderHTTPMediaURL(media.URL) {
		return nativePlan{}, errors.New("站源未返回有效的播放地址")
	}
	tokenBytes := make([]byte, 24)
	if _, err := rand.Read(tokenBytes); err != nil {
		return nativePlan{}, errors.New("无法初始化播放会话")
	}
	plan := nativePlan{
		DanmakuID: choice.danmakuVideo,
		URL:       media.URL, Headers: map[string]string{"User-Agent": UserAgent, "Referer": media.Referer},
		Key: hex.EncodeToString(media.CENCKey), Quality: media.Quality, Qualities: choice.qualities,
		RouteIndex: choice.index, RouteCount: len(choice.media), Session: hex.EncodeToString(tokenBytes),
	}
	if media.Credentials != nil && !media.Credentials.Expires.IsZero() {
		if !time.Now().Before(media.Credentials.Expires) {
			return nativePlan{}, errors.New("播放凭证已过期，请重新解析播放")
		}
		plan.ExpiresAt = media.Credentials.Expires.UnixMilli()
	}
	stream, err := engine.streamServer()
	if err != nil {
		return nativePlan{}, err
	}
	if err := stream.ensureLoopback(ctx); err != nil {
		return nativePlan{}, err
	}
	plan.URL, choice.streamSession = stream.nativeOpen(choice.source, media)
	if len(media.CENCKey) > 0 {
		plan.DecryptedURL = plan.URL + "?decrypt=1"
	}
	choice.created = time.Now()
	engine.registerPlayback(plan.Session, choice, stream)
	if err := ctx.Err(); err != nil {
		engine.nativeReleasePlayback(plan.Session)
		return nativePlan{}, err
	}
	return plan, nil
}

func (engine *nativeEngine) registerPlayback(session string, choice nativePlaybackChoice, stream *nativeStreamServer) {
	engine.mu.Lock()
	if engine.playbacks == nil {
		engine.playbacks = map[string]nativePlaybackChoice{}
	}
	var expired []string
	for token, old := range engine.playbacks {
		if time.Since(old.created) > 12*time.Hour {
			expired = append(expired, old.streamSession)
			delete(engine.playbacks, token)
		}
	}
	if len(engine.playbacks) >= 8 {
		oldest := ""
		for token, old := range engine.playbacks {
			if oldest == "" || old.created.Before(engine.playbacks[oldest].created) {
				oldest = token
			}
		}
		expired = append(expired, engine.playbacks[oldest].streamSession)
		delete(engine.playbacks, oldest)
	}
	engine.playbacks[session] = choice
	activeStream := stream
	if activeStream == nil {
		activeStream = engine.stream
	}
	engine.mu.Unlock()
	if activeStream != nil {
		for _, token := range expired {
			if token != "" {
				activeStream.nativeRelease(token)
			}
		}
	}
}

func (engine *nativeEngine) attachLocalDecryptedStream(ctx context.Context, plan nativePlan) nativePlan {
	if !plan.Local || plan.Key == "" || plan.URL == "" {
		return plan
	}
	key, err := hex.DecodeString(plan.Key)
	if err != nil || len(key) == 0 {
		return plan
	}
	stream, err := engine.streamServer()
	if err != nil {
		return plan
	}
	if err := stream.ensureLoopback(ctx); err != nil {
		return plan
	}
	decryptedURL, streamSession := stream.nativeOpenLocalCENC(plan.URL, key)
	plan.DecryptedURL = decryptedURL
	plan.Session = streamSession
	engine.registerPlayback(plan.Session, nativePlaybackChoice{
		streamSession: streamSession,
		created:       time.Now(),
	}, stream)
	return plan
}

func (engine *nativeEngine) attachLocalPlayback(ctx context.Context, plan nativePlan, dramaID string, index int) nativePlan {
	plan = engine.attachLocalDecryptedStream(ctx, plan)
	if !plan.Local || engine.downloads == nil {
		return plan
	}
	record, file, ok := engine.downloads.recordSnapshot(dramaID, index)
	if !ok {
		return plan
	}
	cached, hasOffline := readOfflineDanmaku(file)
	var danmakuSource, danmakuSeries, danmakuVideo string
	if engine.downloader != nil {
		if p, found := engine.downloader.provider(record.Drama.Source); found {
			if dm, supported := providerAs[DanmakuProvider](p); supported {
				task := Task{
					DramaID:    record.Drama.ID,
					DramaTitle: record.Drama.Title,
					Chapter:    record.Chapter,
					Index:      record.Index,
				}
				if series, video, valid := dm.DanmakuIDs(task); valid {
					danmakuSource, danmakuSeries, danmakuVideo = p.Descriptor().ID, series, video
				}
			}
		}
	}
	danmakuID := danmakuVideo
	if danmakuID == "" && hasOffline {
		danmakuID = cached.EpisodeID
	}
	if danmakuID == "" {
		return plan
	}
	localFile := ""
	if hasOffline {
		localFile = file
	}
	if plan.Session != "" {
		engine.mu.Lock()
		if choice, exists := engine.playbacks[plan.Session]; exists {
			choice.source = record.Drama.Source
			choice.danmakuID = danmakuID
			choice.danmakuFile = localFile
			choice.danmakuSource = danmakuSource
			choice.danmakuSeries = danmakuSeries
			choice.danmakuVideo = danmakuVideo
			engine.playbacks[plan.Session] = choice
		}
		engine.mu.Unlock()
	} else {
		tokenBytes := make([]byte, 24)
		if _, err := rand.Read(tokenBytes); err != nil {
			return plan
		}
		plan.Session = hex.EncodeToString(tokenBytes)
		engine.registerPlayback(plan.Session, nativePlaybackChoice{
			source:        record.Drama.Source,
			danmakuID:     danmakuID,
			danmakuFile:   localFile,
			danmakuSource: danmakuSource,
			danmakuSeries: danmakuSeries,
			danmakuVideo:  danmakuVideo,
			created:       time.Now(),
		}, nil)
	}
	plan.DanmakuID = danmakuID
	plan.DanmakuLocal = hasOffline
	return plan
}

func (engine *nativeEngine) nativeLocalFilePlayback(ctx context.Context, input nativeInput) (nativePlan, error) {
	if err := ctx.Err(); err != nil {
		return nativePlan{}, err
	}
	target := strings.TrimSpace(input.File)
	if target == "" {
		return nativePlan{}, errors.New("请选择本地视频文件")
	}
	info, err := os.Stat(target)
	if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 {
		return nativePlan{}, errors.New("本地视频文件不存在或无法读取")
	}
	plan := nativePlan{
		URL: target, Local: true, Headers: map[string]string{}, RouteCount: 1,
	}
	engine.attachLocalFileDanmaku(&plan, input)
	return plan, nil
}

func (engine *nativeEngine) attachLocalFileDanmaku(plan *nativePlan, input nativeInput) {
	var danmakuSource, danmakuSeries, danmakuVideo string
	task := Task{DramaID: input.Drama.ID, DramaTitle: input.Drama.Title, Chapter: input.Chapter, Index: input.Index}
	if engine.downloader != nil {
		if p, found := engine.downloader.provider(SourceFromDramaID(input.Drama.ID)); found {
			if danmaku, supported := providerAs[DanmakuProvider](p); supported {
				if series, video, valid := danmaku.DanmakuIDs(task); valid {
					danmakuSource, danmakuSeries, danmakuVideo = p.Descriptor().ID, series, video
				}
			}
		}
	}
	localFile := ""
	if engine.downloads != nil {
		if _, file, ok := engine.downloads.recordSnapshot(input.Drama.ID, input.Index); ok {
			if _, cached := readOfflineDanmaku(file); cached {
				localFile = file
			}
		}
	}
	danmakuID := danmakuVideo
	if danmakuID == "" && localFile != "" {
		if cached, ok := readOfflineDanmaku(localFile); ok {
			danmakuID = cached.EpisodeID
		}
	}
	if danmakuID == "" {
		return
	}
	tokenBytes := make([]byte, 24)
	if _, err := rand.Read(tokenBytes); err != nil {
		return
	}
	plan.Session = hex.EncodeToString(tokenBytes)
	plan.DanmakuID = danmakuID
	plan.DanmakuLocal = localFile != ""
	engine.registerPlayback(plan.Session, nativePlaybackChoice{
		source:        SourceFromDramaID(input.Drama.ID),
		danmakuID:     danmakuID,
		danmakuFile:   localFile,
		danmakuSource: danmakuSource,
		danmakuSeries: danmakuSeries,
		danmakuVideo:  danmakuVideo,
		created:       time.Now(),
	}, nil)
}

func (engine *nativeEngine) nativeNextPlayback(ctx context.Context, session string) (nativePlan, error) {
	engine.mu.Lock()
	choice, exists := engine.playbacks[session]
	engine.mu.Unlock()
	if !exists {
		return nativePlan{}, errors.New("播放线路已失效，请重新解析播放")
	}
	choice.index++
	return engine.nativeOpenPlayback(ctx, choice)
}

func (engine *nativeEngine) nativeReleasePlayback(session string) {
	engine.mu.Lock()
	choice, exists := engine.playbacks[session]
	delete(engine.playbacks, session)
	stream := engine.stream
	engine.mu.Unlock()
	if exists && stream != nil && choice.streamSession != "" {
		stream.nativeRelease(choice.streamSession)
	}
}
