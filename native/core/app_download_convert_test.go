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
