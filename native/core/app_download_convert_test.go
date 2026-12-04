package core

import (
	"os"
	"path/filepath"
	"testing"
)

func TestConversionFolderLookupError(t *testing.T) {
	manager := &nativeDownloads{root: t.TempDir()}
	if err := os.WriteFile(filepath.Join(manager.root, "source"), []byte("file"), 0600); err != nil {
		t.Fatal(err)
	}
	taken, err := manager.outputFolderTakenLocked("drama", "source/title")
	if taken || err == nil {
		t.Fatalf("expected lookup error, got taken=%v err=%v", taken, err)
	}
	record := nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{Folder: "source/job", Drama: LibraryDrama{Source: "source", Title: "title"}}}
	if _, err := manager.outputPathLocked(record); err == nil {
		t.Fatal("expected output path error")
	}
}

func TestConversionRetryReusesRecordedOutput(t *testing.T) {
	root := t.TempDir()
	id := nativeDownloadID("hongguo:1", 1)
	record := &nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{ID: id, State: "converting", Drama: LibraryDrama{ID: "hongguo:1", Source: "hongguo", Title: "剧"}, Index: 1}, File: "media.mp4"}
	manager := &nativeDownloads{root: root, jobs: map[string]*nativeDownloadRecord{id: record}, converting: map[string]bool{id: true}}
	dir := manager.jobDirectory(record.nativeDownloadJob)
	if err := os.Mkdir(dir, 0700); err != nil {
		t.Fatal(err)
	}
	write := func(file string) {
		t.Helper()
		if err := os.WriteFile(file, []byte("video"), 0600); err != nil {
			t.Fatal(err)
		}
	}
	write(filepath.Join(dir, record.File))
	temporary := filepath.Join(dir, nativeConversionFile)
	write(temporary)
	index := filepath.Join(root, "index.json")
	if err := os.Mkdir(index, 0700); err != nil {
		t.Fatal(err)
	}
	if err := manager.finishConversion(id, "done", 0); err == nil || record.Output != "" {
		t.Fatal("failed reservation must leave output unassigned")
	}
	if _, err := os.Stat(filepath.Join(root, "剧")); !os.IsNotExist(err) {
		t.Fatalf("unregistered output folder: %v", err)
	}
	if err := os.Remove(index); err != nil {
		t.Fatal(err)
	}

	record.Output = "剧/第1集.mp4"
	if err := manager.saveLocked(); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(filepath.Join(root, "剧"), 0700); err != nil {
		t.Fatal(err)
	}
	write(temporary)
	if err := os.Rename(index, index+".saved"); err != nil {
		t.Fatal(err)
	}
	if err := os.Mkdir(index, 0700); err != nil {
		t.Fatal(err)
	}
	manager.converting[id] = true
	if err := manager.finishConversion(id, "done", 0); err == nil || record.State != "converting" {
		t.Fatal("expected final index write failure")
	}
	if err := os.Remove(index); err != nil {
		t.Fatal(err)
	}
	if err := os.Rename(index+".saved", index); err != nil {
		t.Fatal(err)
	}
	restarted := &nativeDownloads{root: root, jobs: map[string]*nativeDownloadRecord{}, converting: map[string]bool{id: true}}
	if err := restarted.load(); err != nil {
		t.Fatal(err)
	}
	write(temporary)
	if err := restarted.finishConversion(id, "done", 0); err != nil {
		t.Fatal(err)
	}
	outputs, err := filepath.Glob(filepath.Join(root, "*", "*.mp4"))
	if err != nil || len(outputs) != 1 || outputs[0] != manager.outputFile(record.Output) || restarted.jobs[id].State != "completed" {
		t.Fatalf("retry outputs=%v, err=%v, record=%+v", outputs, err, restarted.jobs[id])
	}
}
