"""Check a restored volume, by being able to run with it mounted, and it having files on it.

Longhorn checks every block against its hash as it restores it, so reading the files would add little. This only asks the
filesystem how much it holds, which doesn't need permission to read the files, however many there are.
"""

import os
import sys

# A new ext4 filesystem has 10 reserved inodes and lost+found
EMPTY = 11

usage = os.statvfs("/restored")
files = usage.f_files - usage.f_ffree - EMPTY
print(f"It mounted, and has {files} files and folders, using {(usage.f_blocks - usage.f_bfree) * usage.f_frsize / 1e6:.0f} MB")
if files <= 0:
    sys.exit("It's empty")
