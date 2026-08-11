#ifndef COMMAND_WORKSPACE_READ_ONLY_FILE_SYSTEM_H
#define COMMAND_WORKSPACE_READ_ONLY_FILE_SYSTEM_H

#include "kernel/fs.h"

/// A real-directory mount whose mutation surface is intentionally absent.
/// The app uses it for signed, app-owned guest tools.
extern const struct fs_ops commandworkspace_readonlyfs;

#endif
