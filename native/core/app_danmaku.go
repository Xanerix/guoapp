package core

import (
	"context"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"time"
)

const (
	DanmakuMaxDurationMS = 24 * 60 * 60 * 1000
	danmakuWindowMS      = 30 * 1000
	danmakuPageLimit     = 90
	danmakuCacheMaxPages = 400
	danmakuCachePace     = 80 * time.Millisecond
	danmakuMaxFileBytes  = 8 << 20
)

type nativeOfflineDanmaku struct {
	Version    int           `json:"version"`
	EpisodeID  string        `json:"episodeId"`
	DurationMS int64         `json:"durationMs"`
	Items      []DanmakuItem `json:"items"`
}

func readOfflineDanmaku(path string) (nativeOfflineDanmaku, bool) {
	cached, _, _, ok := readOfflineDanmakuWithMeta(path)
	return cached, ok
}

func readOfflineDanmakuWithMeta(path string) (nativeOfflineDanmaku, int64, int64, bool) {
	info, err := os.Stat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > danmakuMaxFileBytes {
		return nativeOfflineDanmaku{}, 0, 0, false
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		return nativeOfflineDanmaku{}, 0, 0, false
	}
	var cached nativeOfflineDanmaku
	if json.Unmarshal(raw, &cached) != nil || cached.Version != 1 || cached.EpisodeID == "" {
		return nativeOfflineDanmaku{}, 0, 0, false
	}
	return cached, info.ModTime().UnixNano(), info.Size(), true
}

func sliceOfflineDanmaku(cached nativeOfflineDanmaku, episodeID string, startMS, durationMS int64) DanmakuPage {
	if episodeID == "" {
		episodeID = cached.EpisodeID
	}
	nextMS := min(startMS+danmakuWindowMS, durationMS)
	index := sort.Search(len(cached.Items), func(i int) bool {
		return cached.Items[i].TimeMS >= startMS
	})
	items := make([]DanmakuItem, 0, min(danmakuPageLimit, max(0, len(cached.Items)-index)))
	seen := map[string]bool{}
	for ; index < len(cached.Items); index++ {
		item := cached.Items[index]
		if item.TimeMS >= nextMS {
			break
		}
		if item.ID == "" || len(item.ID) > 120 || strings.TrimSpace(item.Text) == "" || seen[item.ID] {
			continue
		}
		if len(items) == danmakuPageLimit {
			if item.TimeMS > startMS {
				nextMS = item.TimeMS
			}
			break
		}
		seen[item.ID] = true
		items = append(items, item)
	}
	return DanmakuPage{
		EpisodeID: episodeID,
		Items:     items,
		StartMS:   startMS,
		NextMS:    nextMS,
		Total:     int64(len(cached.Items)),
	}
}

func (engine *nativeEngine) nativeDanmaku(ctx context.Context, input nativeInput) (DanmakuPage, error) {
	if input.StartMS < 0 || input.DurationMS <= input.StartMS || input.DurationMS > DanmakuMaxDurationMS {
		return DanmakuPage{}, errors.New("弹幕时间范围无效")
	}
	engine.mu.Lock()
	choice, exists := engine.playbacks[input.PlaybackSession]
	engine.mu.Unlock()
	if !exists || time.Since(choice.created) > 12*time.Hour {
		return DanmakuPage{}, errors.New("播放会话已过期")
	}
	if choice.danmakuFile != "" {
		if choice.danmakuCached != nil {
			if info, err := os.Stat(choice.danmakuFile); err == nil &&
				info.Mode().IsRegular() &&
				info.ModTime().UnixNano() == choice.danmakuModTime &&
				info.Size() == choice.danmakuFileSize {
				episodeID := choice.danmakuID
				if episodeID == "" {
					episodeID = choice.danmakuVideo
				}
				return sliceOfflineDanmaku(*choice.danmakuCached, episodeID, input.StartMS, input.DurationMS), ctx.Err()
			}
		}
		if cached, modTime, fileSize, ok := readOfflineDanmakuWithMeta(choice.danmakuFile); ok {
			copyCached := cached
			engine.mu.Lock()
			if current, ok := engine.playbacks[input.PlaybackSession]; ok && current.danmakuFile == choice.danmakuFile {
				current.danmakuCached = &copyCached
				current.danmakuModTime = modTime
				current.danmakuFileSize = fileSize
				engine.playbacks[input.PlaybackSession] = current
			}
			engine.mu.Unlock()
			episodeID := choice.danmakuID
			if episodeID == "" {
				episodeID = choice.danmakuVideo
			}
			return sliceOfflineDanmaku(cached, episodeID, input.StartMS, input.DurationMS), ctx.Err()
		}
	}
	if choice.danmakuSeries == "" || choice.danmakuVideo == "" {
		return DanmakuPage{}, errors.New("本集暂不支持弹幕")
	}
	p, ok := engine.downloader.provider(choice.danmakuSource)
	if !ok {
		return DanmakuPage{}, errors.New("本集暂不支持弹幕")
	}
	danmaku, ok := providerAs[DanmakuProvider](p)
	if !ok {
		return DanmakuPage{}, errors.New("本集暂不支持弹幕")
	}
	page, err := danmaku.Danmaku(ctx, choice.danmakuSeries, choice.danmakuVideo, input.StartMS, input.DurationMS)
	if err != nil {
		return DanmakuPage{}, err
	}
	engine.mu.Lock()
	_, exists = engine.playbacks[input.PlaybackSession]
	engine.mu.Unlock()
	if !exists {
		return DanmakuPage{}, errors.New("播放会话已过期")
	}
	return page, ctx.Err()
}

func (engine *nativeEngine) cacheDownloadDanmaku(ctx context.Context, jobID string, durationMS int64) (map[string]any, error) {
	manager := engine.downloads
	if manager == nil {
		return nil, errors.New("下载模块尚未就绪")
	}
	manager.mu.Lock()
	if manager.loadErr != nil {
		err := manager.loadErr
		manager.mu.Unlock()
		return nil, err
	}
	if manager.moving {
		manager.mu.Unlock()
		return nil, errors.New("下载目录正在迁移，请稍后重试")
	}
	record := manager.jobs[jobID]
	if record == nil {
		manager.mu.Unlock()
		return nil, errors.New("下载任务不存在，请刷新列表")
	}
	if !nativeDownloadAvailable(record.nativeDownloadJob) {
		manager.mu.Unlock()
		return nil, errNativeBuildSource
	}
	if record.State != "completed" {
		manager.mu.Unlock()
		return nil, errors.New("视频尚未下载完成，暂不能缓存弹幕")
	}
	job := record.nativeDownloadJob
	manager.mu.Unlock()

	duration := durationMS
	if duration <= 0 || duration > DanmakuMaxDurationMS {
		duration = job.DurationMS
	}
	if duration <= 0 || duration > DanmakuMaxDurationMS {
		return nil, errors.New("缺少视频时长信息，无法缓存弹幕")
	}

	p, ok := engine.downloader.provider(job.Drama.Source)
	if !ok {
		return nil, errors.New("该站源暂不支持弹幕")
	}
	danmaku, ok := providerAs[DanmakuProvider](p)
	if !ok {
		return nil, errors.New("该站源暂不支持弹幕")
	}
	task := Task{DramaID: job.Drama.ID, DramaTitle: job.Drama.Title, Chapter: job.Chapter, Index: job.Index}
	series, video, valid := danmaku.DanmakuIDs(task)
	if !valid || series == "" || video == "" {
		return nil, errors.New("本集暂不支持弹幕")
	}

	fetchCtx := withProxySource(ctx, job.Drama.Source)
	items := make([]DanmakuItem, 0, 128)
	seen := map[string]bool{}
	var start int64
	for pageCount := 0; start < duration && pageCount < danmakuCacheMaxPages; pageCount++ {
		if pageCount > 0 {
			timer := time.NewTimer(danmakuCachePace)
			select {
			case <-fetchCtx.Done():
				timer.Stop()
				return nil, fetchCtx.Err()
			case <-timer.C:
			}
		}
		page, err := danmaku.Danmaku(fetchCtx, series, video, start, duration)
		if err != nil {
			return nil, err
		}
		if page.NextMS <= start || page.NextMS > duration {
			return nil, errors.New("弹幕时间范围无效")
		}
		for _, item := range page.Items {
			if item.ID == "" || len(item.ID) > 120 || strings.TrimSpace(item.Text) == "" {
				continue
			}
			if item.TimeMS < start || item.TimeMS >= page.NextMS || seen[item.ID] {
				continue
			}
			seen[item.ID] = true
			items = append(items, item)
		}
		start = page.NextMS
	}
	if start < duration {
		return nil, errors.New("弹幕页数超出上限")
	}
	sort.SliceStable(items, func(i, j int) bool { return items[i].TimeMS < items[j].TimeMS })
	payload, err := json.Marshal(nativeOfflineDanmaku{
		Version:    1,
		EpisodeID:  video,
		DurationMS: duration,
		Items:      items,
	})
	if err != nil {
		return nil, err
	}
	if len(payload) > danmakuMaxFileBytes {
		return nil, errors.New("弹幕数据超过保存上限")
	}

	manager.mu.Lock()
	if manager.loadErr != nil {
		loadErr := manager.loadErr
		manager.mu.Unlock()
		return nil, loadErr
	}
	if manager.moving {
		manager.mu.Unlock()
		return nil, errors.New("下载目录正在迁移，请稍后重试")
	}
	current := manager.jobs[jobID]
	if current == nil || current.State != "completed" {
		manager.mu.Unlock()
		return nil, errors.New("下载任务已变更，取消保存弹幕")
	}
	target := manager.danmakuFile(jobID)
	manager.mu.Unlock()

	if err := os.MkdirAll(filepath.Dir(target), 0700); err != nil {
		return nil, errors.New("无法创建弹幕缓存目录，请检查存储空间")
	}
	if err := nativeDownloadWrite(target, payload); err != nil {
		return nil, errors.New("无法保存弹幕文件，请检查存储空间")
	}

	manager.mu.Lock()
	if manager.loadErr != nil {
		loadErr := manager.loadErr
		manager.mu.Unlock()
		return nil, loadErr
	}
	if manager.moving || manager.danmakuFile(jobID) != target {
		manager.mu.Unlock()
		return nil, errors.New("下载目录正在迁移，请稍后重试")
	}
	current = manager.jobs[jobID]
	if current == nil || current.State != "completed" {
		manager.mu.Unlock()
		return nil, errors.New("下载任务已变更，取消保存弹幕")
	}
	current.DurationMS = duration
	current.DanmakuCached = true
	current.DanmakuCount = len(items)
	current.Revision++
	saveErr := manager.saveLocked()
	manager.mu.Unlock()
	if saveErr != nil {
		return nil, saveErr
	}
	engine.mu.Lock()
	for token, choice := range engine.playbacks {
		if choice.danmakuFile == target {
			choice.danmakuCached = nil
			choice.danmakuModTime = 0
			choice.danmakuFileSize = 0
			engine.playbacks[token] = choice
		}
	}
	engine.mu.Unlock()
	return map[string]any{"count": len(items), "cached": true}, nil
}
