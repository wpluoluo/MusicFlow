package main

import (
	"archive/zip"
	"io"
	"os"
	"path/filepath"
	"strings"
)

// Zips a directory tree; used at build time to create the embedded payload.
func main() {
	src := os.Args[1]
	dst := os.Args[2]
	out, err := os.Create(dst)
	if err != nil {
		panic(err)
	}
	defer out.Close()
	zw := zip.NewWriter(out)
	defer zw.Close()

	err = filepath.Walk(src, func(p string, info os.FileInfo, err error) error {
		if err != nil {
			return err
		}
		if info.IsDir() {
			return nil
		}
		rel, rerr := filepath.Rel(src, p)
		if rerr != nil {
			return rerr
		}
		w, werr := zw.Create(strings.ReplaceAll(rel, "\\", "/"))
		if werr != nil {
			return werr
		}
		in, oerr := os.Open(p)
		if oerr != nil {
			return oerr
		}
		defer in.Close()
		_, cerr := io.Copy(w, in)
		return cerr
	})
	if err != nil {
		panic(err)
	}
}
