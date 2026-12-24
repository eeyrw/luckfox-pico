#!/bin/sh

patch -p1 < 0001-Fix-makefiles-for-out-of-tree-build.patch
patch -p1 < 0002-Fix-adbd-for-non-Ubuntu-systems.patch
patch -p1 < 0003-Fix-build-issue-with-uclibc.patch
patch -p1 < 0005-fix-static-link-zlib.patch
patch -p1 < 0018-fix-adb-can-t-ctrl-c.patch
patch -p1 < 0019-fix-adb-forward-bug.patch
patch -p1 < 0020-specify-login-shell-in-standard-way.patch
