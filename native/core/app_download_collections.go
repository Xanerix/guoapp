package core

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"strings"
)

func (manager *nativeDownloads) jobDirectory(job nativeDownloadJob) string {
	if job.Folder != "" {
		return filepath.Join(manager.root, filepath.FromSlash(job.Folder))
	}
	return filepath.Join(manager.root, job.ID)
}

func (manager *nativeDownloads) localFilesValid(record nativeDownloadRecord) bool {
	if record.Output != "" {
		info, err := os.Stat(manager.outputFile(record.Output))
		return err == nil && info.Mode().IsRegular() && info.Size() > 0 && (record.Bytes <= 0 || info.Size() == record.Bytes)
	}
	return manager.rawFilesValid(record)
}

func (manager *nativeDownloads) rawFilesValid(record nativeDownloadRecord) bool {
	if record.File == "" {
		return false
	}
	directory := manager.jobDirectory(record.nativeDownloadJob)
	seen := map[string]bool{}
	var validate func(string, int) bool
	validate = func(name string, depth int) bool {
		if depth > 8 || len(seen) > 20100 || filepath.Base(name) != name || strings.ContainsAny(name, "/\\:") {
			return false
		}
		if seen[name] {
			return true
		}
		seen[name] = true
		file := filepath.Join(directory, name)
		info, err := os.Stat(file)
		if err != nil || !info.Mode().IsRegular() || info.Size() <= 0 {
			return false
		}
		if name == "media.mp4" && record.Bytes > 0 && info.Size() != record.Bytes {
			return false
		}
		if !strings.HasSuffix(name, ".m3u8") {
			return true
		}
		if info.Size() > 4<<20 {
			return false
		}
		data, err := os.ReadFile(file)
		if err != nil || !strings.HasPrefix(strings.TrimSpace(string(data)), "#EXTM3U") {
			return false
		}
		for _, line := range strings.Split(string(data), "\n") {
			line = strings.TrimSpace(line)
			if line != "" && !strings.HasPrefix(line, "#") && !validate(line, depth+1) {
				return false
			}
			for _, match := range nativePlaylistURI.FindAllStringSubmatch(line, -1) {
				if !validate(match[1], depth+1) {
					return false
				}
			}
		}
		return true
	}
	return validate(record.File, 0)
}

type nativeDownloadControlResult struct {
	Completed []string          `json:"completed"`
	Failures  map[string]string `json:"failures"`
}

func (manager *nativeDownloads) controlBatch(ctx context.Context, ids []string, command string) (nativeDownloadControlResult, error) {
	result := nativeDownloadControlResult{Completed: []string{}, Failures: map[string]string{}}
	if len(ids) == 0 || len(ids) > 500 {
		return result, errors.New("请选择 1 至 500 个下载任务")
	}
	switch command {
	case "pause", "resume", "remove", "archive", "restore":
	default:
		return result, errors.New("批量下载操作无效")
	}
	unique := make([]string, 0, len(ids))
	seen := make(map[string]bool, len(ids))
	for _, id := range ids {
		if seen[id] {
			continue
		}
		seen[id] = true
		if ctx.Err() != nil {
			result.Failures[id] = "操作已停止，尚未处理此任务"
			continue
		}
		unique = append(unique, id)
	}
	if len(unique) == 0 {
		return result, nil
	}

	manager.mu.Lock()
	if manager.loadErr != nil {
		errText := PublicError(manager.loadErr).Error()
		manager.mu.Unlock()
		for _, id := range unique {
			result.Failures[id] = errText
		}
		return result, nil
	}
	if manager.moving {
		manager.mu.Unlock()
		for _, id := range unique {
			result.Failures[id] = "下载目录正在迁移，请稍后重试"
		}
		return result, nil
	}
	previous := make(map[string]nativeDownloadRecord, len(unique))
	applied := make([]string, 0, len(unique))
	cancelIDs := make([]string, 0, len(unique))
	for _, id := range unique {
		job := manager.jobs[id]
		if job == nil {
			result.Failures[id] = "下载任务不存在，请刷新列表"
			continue
		}
		if !nativeDownloadAvailable(job.nativeDownloadJob) {
			result.Failures[id] = PublicError(errNativeBuildSource).Error()
			continue
		}
		switch command {
		case "archive", "restore":
			if job.State != "completed" {
				result.Failures[id] = "只能清理已完成的下载任务，未完成的分集请先暂停或取消"
				continue
			}
			previous[id] = *job
			job.Archived = command == "archive"
		case "pause":
			previous[id] = *job
			if job.State == "queued" || job.State == "downloading" {
				job.State = "paused"
				cancelIDs = append(cancelIDs, id)
			}
		case "resume":
			previous[id] = *job
			if job.State == "paused" || job.State == "failed" {
				job.State, job.Error, job.Archived = manager.resumeState(*job), "", false
			}
		case "remove":
			previous[id] = *job
			job.State, job.Error = "removing", ""
			cancelIDs = append(cancelIDs, id)
		}
		applied = append(applied, id)
	}
	if len(applied) == 0 {
		manager.mu.Unlock()
		return result, nil
	}
	if err := manager.saveLocked(); err != nil {
		for key, value := range previous {
			*manager.jobs[key] = value
		}
		manager.mu.Unlock()
		errText := PublicError(err).Error()
		for _, id := range applied {
			result.Failures[id] = errText
		}
		return result, nil
	}
	for _, key := range cancelIDs {
		if cancel := manager.active[key]; cancel != nil {
			cancel()
		}
	}
	if command != "remove" {
		manager.scheduleLocked()
		manager.mu.Unlock()
		result.Completed = applied
		return result, nil
	}
	var toRemove []nativeDownloadRecord
	var deferred []string
	for _, id := range applied {
		if manager.active[id] == nil && !manager.converting[id] {
			if job := manager.jobs[id]; job != nil {
				toRemove = append(toRemove, *job)
			}
		} else {
			deferred = append(deferred, id)
		}
	}
	manager.mu.Unlock()

	removedIDs := make([]string, 0, len(toRemove))
	failedRemove := make(map[string]bool)
	for _, record := range toRemove {
		if err := manager.removeFiles(record); err != nil {
			failedRemove[record.ID] = true
		} else {
			removedIDs = append(removedIDs, record.ID)
		}
	}
	result.Completed = append(result.Completed, deferred...)
	if len(toRemove) > 0 {
		manager.mu.Lock()
		savedRecords := make(map[string]*nativeDownloadRecord, len(removedIDs))
		for _, id := range removedIDs {
			if job := manager.jobs[id]; job != nil {
				savedRecords[id] = job
				delete(manager.jobs, id)
			}
		}
		for id := range failedRemove {
			if job := manager.jobs[id]; job != nil {
				job.Error = "文件正在使用或无法删除，请退出播放后重试"
			}
			result.Failures[id] = "文件正在使用或无法删除，请退出播放后重试"
		}
		if err := manager.saveLocked(); err != nil {
			for id, job := range savedRecords {
				job.Error = "文件已删除，记录尚未清理，请重试"
				manager.jobs[id] = job
				result.Failures[id] = job.Error
			}
		} else {
			result.Completed = append(result.Completed, removedIDs...)
		}
		manager.scheduleLocked()
		manager.mu.Unlock()
	} else {
		manager.mu.Lock()
		manager.scheduleLocked()
		manager.mu.Unlock()
	}
	return result, nil
}
