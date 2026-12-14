//go:build linux || darwin

package filetransfer

import "syscall"

// AvailableBytes reports free space on the volume that holds path. It returns ok=false when the
// platform or the volume refuses to answer; callers treat that as "keep going" (ADR-005).
func AvailableBytes(path string) (int64, bool) {
	var stats syscall.Statfs_t
	if err := syscall.Statfs(path, &stats); err != nil {
		return 0, false
	}
	return int64(stats.Bavail) * int64(stats.Bsize), true
}
