package core

import (
	"errors"
	"fmt"
	"os"
	"path"
	"path/filepath"
	"strings"
	"unicode"
)

const nativeConversionFile = ".convert.mp4"

type nativeDownloadConversion struct {
	Input  string `json:"input"`
	Key    string `json:"key"`
	Output string `json:"output"`
}

var nativeReservedFileNames = map[string]bool{"CON": true, "PRN": true, "AUX": true, "NUL": true,
	"COM1": true, "COM2": true, "COM3": true, "COM4": true, "COM5": true, "COM6": true, "COM7": true, "COM8": true, "COM9": true,
	"LPT1": true, "LPT2": true, "LPT3": true, "LPT4": true, "LPT5": true, "LPT6": true, "LPT7": true, "LPT8": true, "LPT9": true}

func nativeDownloadEpisodeFile(index int) string {
	return fmt.Sprintf("第%d集.mp4", index)
}

func nativeDownloadNameTrimmed(r rune) bool {
	return unicode.IsSpace(r) || r == '.'
}

func nativeDownloadFolderName(title string) string {
	runes := []rune(title)
	for index, r := range runes {
		if r < 0x20 || r == 0x7f || strings.ContainsRune(`<>:"/\|?*`, r) {
			runes[index] = '_'
		}
	}
	name := strings.TrimFunc(string(runes[:min(len(runes), 60)]), nativeDownloadNameTrimmed)
	if name == "" {
		return "未命名"
	}
	if stem, _, _ := strings.Cut(strings.ToUpper(name), "."); nativeReservedFileNames[stem] {
		name = "_" + name
	}
	return name
}

func nativeDownloadNameValid(name string) bool {
	if name == "" || len([]rune(name)) > 80 || strings.TrimFunc(name, nativeDownloadNameTrimmed) != name {
		return false
	}
	for _, r := range name {
		if r < 0x20 || r == 0x7f || strings.ContainsRune(`<>:"/\|?*`, r) {
			return false
		}
	}
	stem, _, _ := strings.Cut(strings.ToUpper(name), ".")
	return !nativeReservedFileNames[stem]
}

func nativeDownloadOutputValid(job nativeDownloadJob, output string) bool {
	parts := strings.Split(output, "/")
	if len(parts) == 3 {
		if parts[0] != job.Drama.Source {
			return false
		}
		parts = parts[1:]
	}
	return len(parts) == 2 && nativeDownloadNameValid(parts[0]) && parts[1] == nativeDownloadEpisodeFile(job.Index)
}

func (manager *nativeDownloads) outputFile(output string) string {
	return filepath.Join(manager.root, filepath.FromSlash(output))
}

func (manager *nativeDownloads) outputFolderTakenLocked(drama, folder string) (bool, error) {
	if strings.EqualFold(folder, "exports") || strings.EqualFold(folder, "danmaku") {
		return true, nil
	}
	for _, other := range manager.jobs {
		if other.Drama.ID != drama && other.Output != "" && strings.EqualFold(path.Dir(other.Output), folder) {
			return true, nil
		}
	}
	if parent := path.Dir(folder); parent != "." {
		info, err := os.Lstat(manager.outputFile(parent))
		if err != nil && !os.IsNotExist(err) {
			return false, err
		}
		if err == nil && !info.IsDir() {
			return false, fmt.Errorf("%s is not a directory", parent)
		}
	}
	_, err := os.Lstat(manager.outputFile(folder))
	if os.IsNotExist(err) {
		return false, nil
	}
	return err == nil, err
}

func (manager *nativeDownloads) outputPathLocked(record nativeDownloadRecord) (string, error) {
	file := nativeDownloadEpisodeFile(record.Index)
	if record.Output != "" {
		return record.Output, nil
	}
	for _, other := range manager.jobs {
		if other.Drama.ID == record.Drama.ID && other.Output != "" {
			return path.Dir(other.Output) + "/" + file, nil
		}
	}
	prefix := ""
	if record.Folder != "" {
		prefix = record.Drama.Source + "/"
	}
	base := nativeDownloadFolderName(record.Drama.Title)
	folder := base
	for attempt := 2; ; attempt++ {
		taken, err := manager.outputFolderTakenLocked(record.Drama.ID, prefix+folder)
		if err != nil {
			return "", err
		}
		if !taken {
			return prefix + folder + "/" + file, nil
		}
		folder = fmt.Sprintf("%s (%d)", base, attempt)
	}
}

func (manager *nativeDownloads) resumeState(record nativeDownloadRecord) string {
	if record.File != "" && manager.rawFilesValid(record) {
		return "converting"
	}
	return "queued"
}

func (manager *nativeDownloads) removeFiles(record nativeDownloadRecord) error {
	if err := os.RemoveAll(manager.jobDirectory(record.nativeDownloadJob)); err != nil {
		return err
	}
	if err := os.Remove(manager.danmakuFile(record.ID)); err != nil && !os.IsNotExist(err) {
		return err
	}
	if record.Output == "" {
		return nil
	}
	file := manager.outputFile(record.Output)
	if err := os.Remove(file); err != nil && !os.IsNotExist(err) {
		return err
	}
	_ = os.Remove(filepath.Dir(file))
	return nil
}

func (manager *nativeDownloads) beginConversion(id string) (nativeDownloadConversion, error) {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	if manager.loadErr != nil {
		return nativeDownloadConversion{}, manager.loadErr
	}
	if manager.moving {
		return nativeDownloadConversion{}, errors.New("下载目录正在迁移，请稍后重试")
	}
	record := manager.jobs[id]
	if record == nil || record.State != "converting" {
		return nativeDownloadConversion{}, errors.New("该集不需要处理，请刷新列表")
	}
	if !nativeDownloadAvailable(record.nativeDownloadJob) {
		return nativeDownloadConversion{}, errNativeBuildSource
	}
	if manager.converting[id] {
		return nativeDownloadConversion{}, errors.New("该集正在处理")
	}
	if !manager.rawFilesValid(*record) {
		record.State, record.Error = "failed", "下载文件不完整，点击重试重新下载"
		_ = manager.saveLocked()
		return nativeDownloadConversion{}, errors.New(record.Error)
	}
	manager.converting[id] = true
	directory := manager.jobDirectory(record.nativeDownloadJob)
	return nativeDownloadConversion{Input: filepath.Join(directory, record.File), Key: record.Key,
		Output: filepath.Join(directory, nativeConversionFile)}, nil
}

func (manager *nativeDownloads) finishConversion(id, result string, durationMS int64) error {
	if result != "done" && result != "failed" && result != "cancel" {
		return errors.New("无效的处理结果")
	}
	manager.mu.Lock()
	if !manager.converting[id] {
		manager.mu.Unlock()
		return errors.New("该集没有正在进行的处理")
	}
	record := manager.jobs[id]
	if record == nil {
		delete(manager.converting, id)
		manager.mu.Unlock()
		return nil
	}
	directory := manager.jobDirectory(record.nativeDownloadJob)
	temporary := filepath.Join(directory, nativeConversionFile)
	if record.State == "removing" {
		snapshot := *record
		manager.mu.Unlock()
		rmErr := manager.removeFiles(snapshot)
		manager.mu.Lock()
		defer manager.mu.Unlock()
		delete(manager.converting, id)
		if manager.moving {
			return nil
		}
		if current := manager.jobs[id]; current != nil {
			if rmErr != nil {
				current.State, current.Error = "failed", "文件无法删除，请稍后重试"
			} else {
				delete(manager.jobs, id)
			}
			return manager.saveLocked()
		}
		return nil
	}
	delete(manager.converting, id)
	if record.State != "converting" || result == "cancel" {
		manager.mu.Unlock()
		_ = os.Remove(temporary)
		return nil
	}
	if result == "failed" {
		record.State, record.Error = "failed", "转换失败，点击重试"
		saveErr := manager.saveLocked()
		manager.mu.Unlock()
		_ = os.Remove(temporary)
		return saveErr
	}
	output, err := manager.outputPathLocked(*record)
	if err != nil {
		record.State, record.Error = "failed", "无法读取视频保存目录："+err.Error()
		saveErr := manager.saveLocked()
		manager.mu.Unlock()
		_ = os.Remove(temporary)
		return saveErr
	}
	target := manager.outputFile(output)
	info, err := os.Stat(temporary)
	if err == nil && (!info.Mode().IsRegular() || info.Size() <= 0) {
		err = errors.New("empty conversion")
	}
	if err == nil && record.Output == "" {
		record.Output = output
		if saveErr := manager.saveLocked(); saveErr != nil {
			record.Output = ""
			manager.mu.Unlock()
			_ = os.Remove(temporary)
			return saveErr
		}
	}
	if err == nil {
		err = os.MkdirAll(filepath.Dir(target), 0700)
	}
	if err == nil {
		err = os.Rename(temporary, target)
	}
	if err != nil {
		record.State, record.Error = "failed", "无法保存视频文件，点击重试"
		saveErr := manager.saveLocked()
		manager.mu.Unlock()
		_ = os.Remove(temporary)
		return saveErr
	}
	previous := *record
	record.State, record.Error = "completed", ""
	record.File, record.Key = "", ""
	record.Bytes, record.Total = info.Size(), info.Size()
	if durationMS > 0 && durationMS <= DanmakuMaxDurationMS {
		record.DurationMS = durationMS
	}
	if err := manager.saveLocked(); err != nil {
		*record = previous
		manager.mu.Unlock()
		return err
	}
	manager.mu.Unlock()
	_ = os.RemoveAll(directory)
	return nil
}
