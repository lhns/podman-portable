# Prepended to every sh probe: etok maps a tool's error message to an errno name, R prints a result line.
etok() { case "$1" in
  *"Operation not permitted"*) echo EPERM;; *"No such file"*) echo ENOENT;; *"Permission denied"*) echo EACCES;;
  *"ross-device"*) echo EXDEV;; *"Too many levels"*) echo ELOOP;; *"Not a directory"*) echo ENOTDIR;;
  *"Invalid argument"*) echo EINVAL;; *"File name too long"*) echo ENAMETOOLONG;; *"No space"*) echo ENOSPC;;
  *"Disk quota"*) echo EDQUOT;; *"Read-only"*) echo EROFS;; *"not implemented"*) echo ENOSYS;; *"Input/output"*|*"I/O error"*) echo EIO;;
  *"File exists"*) echo EEXIST;; *"Is a directory"*) echo EISDIR;; *) echo fail;; esac; }
R() { echo "R $*"; }
