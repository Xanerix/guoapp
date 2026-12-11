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

func TestNativeDecodeCoverECB(t *testing.T) {
	// 真实站点的 AES-128-ECB 密文头部（无 IV、无填充），解密后应当是 JPEG 头。
	sample := []byte{
		0x59, 0x3a, 0xb2, 0xa1, 0x96, 0xed, 0x0a, 0x21, 0x9a, 0x12, 0x79, 0x6b, 0x4a, 0xbf, 0x0b, 0x62,
		0xc6, 0xb9, 0x66, 0x93, 0x02, 0xf1, 0xd0, 0x72, 0x4a, 0x79, 0x28, 0x30, 0xf3, 0x09, 0xec, 0x06,
	}
	snapshot := append([]byte(nil), sample...)
	decoded := nativeDecodeCover(sample)
	if !nativeIsCoverImage(decoded) || !bytes.HasPrefix(decoded, []byte{0xff, 0xd8, 0xff}) {
		t.Fatalf("ECB sample did not decode to JPEG: head=%x", decoded[:min(4, len(decoded))])
	}
	if !bytes.Equal(sample, snapshot) {
		t.Fatalf("nativeDecodeCover mutated ECB input slice")
	}

	// 大于 256 字节探针窗口的完整密文，覆盖探针命中后的剩余块续解路径。
	png := append([]byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}, bytes.Repeat([]byte{0x31, 0x57, 0x9b, 0xdf}, 98)...)
	block, err := aes.NewCipher([]byte("525202f9149e061d"))
	if err != nil {
		t.Fatalf("new ecb cipher: %v", err)
	}
	encrypted := make([]byte, len(png))
	for offset := 0; offset < len(png); offset += aes.BlockSize {
		block.Encrypt(encrypted[offset:offset+aes.BlockSize], png[offset:offset+aes.BlockSize])
	}
	if got := nativeDecodeCover(encrypted); !bytes.Equal(got, png) {
		t.Fatalf("large ECB payload mismatch: got len %d, want len %d", len(got), len(png))
	}

	unaligned := append(append([]byte(nil), sample...), 0x00)
	if got := nativeDecodeCover(unaligned); !bytes.Equal(got, unaligned) {
		t.Fatalf("expected non-block-aligned payload to fall back unchanged")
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

func TestNativeDecodeCoverDeclaredAESCBC(t *testing.T) {
	jpeg := append([]byte{0xff, 0xd8, 0xff, 0xe0}, bytes.Repeat([]byte{0x2a, 0x7f, 0x01}, 40)...)
	key := []byte("0123456789abcdef")
	iv := []byte("fedcba9876543210")
	block, err := aes.NewCipher(key)
	if err != nil {
		t.Fatal(err)
	}
	padded := append([]byte(nil), jpeg...)
	pad := aes.BlockSize - len(padded)%aes.BlockSize
	for range pad {
		padded = append(padded, byte(pad))
	}
	encrypted := make([]byte, len(padded))
	cipher.NewCBCEncrypter(block, iv).CryptBlocks(encrypted, padded)

	decrypt := &CoverDecrypt{
		Type:    "aes-cbc",
		Key:     "30313233343536373839616263646566",
		IV:      "66656463626139383736353433323130",
		Padding: "pkcs7",
	}
	if got := nativeDecodeCoverWith(encrypted, decrypt); !bytes.Equal(got, jpeg) {
		t.Fatalf("declared aes-cbc cover mismatch: got len %d, want len %d", len(got), len(jpeg))
	}
	if got := nativeDecodeCover(encrypted); bytes.Equal(got, jpeg) {
		t.Fatalf("undeclared cover should not decode with module key")
	}
	bad := &CoverDecrypt{Type: "aes-cbc", Key: "00112233445566778899aabbccddeeff", IV: decrypt.IV, Padding: "pkcs7"}
	if got := nativeDecodeCoverWith(encrypted, bad); bytes.Equal(got, jpeg) {
		t.Fatalf("wrong key should not decode cover")
	}
}

func TestValidateCoverDecrypt(t *testing.T) {
	valid := &CoverDecrypt{Type: "aes-cbc", Key: "30313233343536373839616263646566", IV: "66656463626139383736353433323130"}
	if err := validateCoverDecrypt(valid); err != nil {
		t.Fatalf("valid coverDecrypt rejected: %v", err)
	}
	if err := validateCoverDecrypt(nil); err != nil {
		t.Fatalf("nil coverDecrypt rejected: %v", err)
	}
	for _, bad := range []*CoverDecrypt{
		{Type: "aes-ecb", Key: valid.Key, IV: valid.IV},
		{Type: "aes-cbc", Key: "xyz", IV: valid.IV},
		{Type: "aes-cbc", Key: valid.Key, IV: "00"},
		{Type: "aes-cbc", Key: valid.Key, IV: valid.IV, Padding: "zero"},
	} {
		if err := validateCoverDecrypt(bad); err == nil {
			t.Fatalf("invalid coverDecrypt accepted: %+v", bad)
		}
	}
}
