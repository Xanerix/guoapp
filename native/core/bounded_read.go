package core

import (
	"bytes"
	"errors"
	"io"
	"os"
)

var errBodyTooLarge = errors.New("内容超过大小限制")

func readNativeCacheFile(path string, limit int64) ([]byte, error) {
	file, err := os.Open(path)
	if err != nil {
		return nil, err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil {
		return nil, err
	}
	if info.Size() > limit {
		return nil, errBodyTooLarge
	}
	return readSizedBody(file, info.Size())
}

func readMediaBody(reader io.Reader, length, limit int64) ([]byte, error) {
	if length > limit {
		return nil, errBodyTooLarge
	}
	if length > 0 && length <= 4<<20 {
		return readSizedBody(reader, length)
	}
	if length > 0 {
		limit = length
	}
	data, err := io.ReadAll(io.LimitReader(reader, limit+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) > limit {
		return nil, errBodyTooLarge
	}
	if length > 0 && int64(len(data)) < length {
		return nil, io.ErrUnexpectedEOF
	}
	return data, nil
}

func readSizedBody(reader io.Reader, length int64) ([]byte, error) {
	body := bytes.NewBuffer(make([]byte, 0, length+bytes.MinRead+1))
	n, err := body.ReadFrom(io.LimitReader(reader, length+1))
	if err != nil {
		return nil, err
	}
	if n < length {
		return nil, io.ErrUnexpectedEOF
	}
	if n > length {
		return nil, errBodyTooLarge
	}
	return body.Bytes(), nil
}
