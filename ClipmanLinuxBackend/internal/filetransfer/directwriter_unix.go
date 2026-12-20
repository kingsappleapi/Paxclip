//go:build !windows

package filetransfer

import "syscall"

const openNoFollowFlag = syscall.O_NOFOLLOW
