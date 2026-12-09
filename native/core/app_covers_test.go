package core

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"os"
	"path/filepath"
	"testing"
	"time"
)

func TestNativeDecodeCoverSingleByteXOR(t *testing.T) {
	png := append([]byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}, bytes.Repeat([]byte{0x42, 0x19, 0xef}, 120)...)
	key := byte(0x5a)
	encrypted := make([]byte, len(png)+1)
	encrypted[0] = key
	for index, value := range png {
		encrypted[index+1] = value ^ key
	}
	snapshot := append([]byte(nil), encrypted...)

	decoded := nativeDecodeCover(encrypted)
	if !bytes.Equal(decoded, png) {
		t.Fatalf("decoded png mismatch: got len %d, want len %d", len(decoded), len(png))
	}
	if !bytes.Equal(encrypted, snapshot) {
		t.Fatalf("nativeDecodeCover mutated input slice")
	}

	webp := append([]byte("RIFF\x24\x00\x00\x00WEBP"), bytes.Repeat([]byte{0x7c}, 20)...)
	webpEncrypted := make([]byte, len(webp)+1)
	webpEncrypted[0] = 0xc3
	for index, value := range webp {
		webpEncrypted[index+1] = value ^ 0xc3
	}
	if got := nativeDecodeCover(webpEncrypted); !bytes.Equal(got, webp) {
		t.Fatalf("decoded webp mismatch")
	}
}

func TestNativeDecodeCoverSingleByteXORRejectsInvalidOrTooShort(t *testing.T) {
	shortJPEG := []byte{0x33, 0xff ^ 0x33, 0xd8 ^ 0x33, 0xff ^ 0x33, 0x01, 0x02}
	if got := nativeDecodeCover(shortJPEG); !bytes.Equal(got, shortJPEG) {
		t.Fatalf("expected short payload to fall back unchanged")
	}

	garbage := bytes.Repeat([]byte{0x11, 0x22, 0x33, 0x44}, 16)
	if got := nativeDecodeCover(garbage); !bytes.Equal(got, garbage) {
		t.Fatalf("expected unrecognized payload to fall back unchanged")
	}
}

func TestNativeDecodeCoverFixedKeysTakePrecedenceOverSingleByteXOR(t *testing.T) {
	xorKey := []byte("2019ysapp7527")
	collision := make([]byte, 32)
	collision[0] = 0xaa
	collision[1] = 0xff ^ collision[0]
	collision[2] = 0xd8 ^ collision[0]
	collision[3] = 0xff ^ collision[0]
	want := make([]byte, len(collision))
	for index := 0; index < 4; index++ {
		want[index] = collision[index] ^ xorKey[index]
	}
	copy(want[4:12], "ftypavif")
	for index := 12; index < len(want); index++ {
		want[index] = byte(index)
	}
	for index := 4; index < len(collision); index++ {
		collision[index] = want[index] ^ xorKey[index%len(xorKey)]
	}

	if got := nativeDecodeCover(collision); !bytes.Equal(got, want) {
		t.Fatalf("expected fixed XOR key branch to win over single-byte XOR fallback")
	}

	jpeg := append([]byte{0xff, 0xd8, 0xff, 0xe0}, bytes.Repeat([]byte{0x21}, 28)...)
	block, err := aes.NewCipher([]byte("f5d965df75336270"))
	if err != nil {
		t.Fatalf("new aes cipher: %v", err)
	}
	encrypted := make([]byte, len(jpeg))
	cipher.NewCBCEncrypter(block, []byte("97b60394abc2fbe1")).CryptBlocks(encrypted, jpeg)
	if got := nativeDecodeCover(encrypted); !bytes.Equal(got, jpeg) {
		t.Fatalf("expected AES-CBC cover to decode cleanly")
	}
}

func TestCachedPathsPromotesLegacyHEICAndKeepsMigratedEntry(t *testing.T) {
	cacheDir := t.TempDir()
	downloader := &Downloader{}
	cache := newNativeCoverCache(cacheDir, downloader)
	if err := os.MkdirAll(cache.directory, 0700); err != nil {
		t.Fatal(err)
	}
	drama := LibraryDrama{
		ID:     "hongguo:1",
		Source: "hongguo",
		Cover:  "https://example.com/a.heic",
	}
	key, _, _, ok := cache.coverKey(drama)
	if !ok {
		t.Fatal("coverKey failed")
	}
	heicBytes := append([]byte{0, 0, 0, 24, 'f', 't', 'y', 'p', 'h', 'e', 'i', 'c'}, make([]byte, 20)...)
	imgPath := filepath.Join(cache.directory, key+".img")
	if err := os.WriteFile(imgPath, heicBytes, 0600); err != nil {
		t.Fatal(err)
	}
	now := time.Now()
	cache.scanned = true
	cache.entries[key] = nativeCoverEntry{
		size:      int64(len(heicBytes)),
		updatedAt: now,
		usedAt:    now,
		heic:      false,
		heicKnown: false,
	}
	cache.size = int64(len(heicBytes))

	if paths := cache.cachedPaths([]LibraryDrama{drama}); len(paths) != 0 {
		t.Fatalf("HEIC cover should not be returned as direct img path: %v", paths)
	}
	if _, err := os.Stat(filepath.Join(cache.directory, key+".heic")); err != nil {
		t.Fatalf("expected legacy HEIC .img to be renamed to .heic: %v", err)
	}
	if entry, exists := cache.entries[key]; !exists || !entry.heic || !entry.heicKnown {
		t.Fatalf("unexpected entry after promotion: exists=%v entry=%+v", exists, entry)
	}

	cache.entries[key] = nativeCoverEntry{
		size:      int64(len(heicBytes)),
		updatedAt: now,
		usedAt:    now,
		heic:      false,
		heicKnown: false,
	}
	if paths := cache.cachedPaths([]LibraryDrama{drama}); len(paths) != 0 {
		t.Fatalf("migrated HEIC cover should not be returned as img path: %v", paths)
	}
	if entry, exists := cache.entries[key]; !exists || !entry.heic || !entry.heicKnown {
		t.Fatalf("concurrently migrated HEIC entry should not be dropped: exists=%v entry=%+v", exists, entry)
	}
}
