#ifndef COMMAND_WORKSPACE_GET_COMPAT_H
#define COMMAND_WORKSPACE_GET_COMPAT_H

/*
 * ios_system builds selected Darwin command sources without Apple's private
 * compatibility framework.  Keep the public behavior deterministic for the
 * commands that only use this header to select an OS compatibility mode.
 */
#define COMPAT_MODE(function_name, mode_name) (1)

#endif
