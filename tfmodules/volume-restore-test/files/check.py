"""Check that a restored volume has files on it (see this module's README for why it doesn't read them)."""

import os
import sys

# A new ext4 filesystem has 10 reserved inodes and lost+found
EMPTY = 11

usage = os.statvfs("/restored")
files = usage.f_files - usage.f_ffree - EMPTY
megabytes = (usage.f_blocks - usage.f_bfree) * usage.f_frsize / 1e6
print(f"It mounted, and has {files} files and folders, using {megabytes:.0f} MB")
if files <= 0 and not os.environ.get("MAY_BE_EMPTY"):
    sys.exit("It's empty")
