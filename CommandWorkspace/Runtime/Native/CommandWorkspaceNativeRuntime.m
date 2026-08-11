#import "CommandWorkspaceNativeRuntime.h"
#import "CommandWorkspaceReadOnlyFileSystem.h"

#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <signal.h>
#include <string.h>

#include "fs/devices.h"
#include "fs/fd.h"
#include "fs/path.h"
#include "fs/real.h"
#include "fs/tty.h"
#include "kernel/calls.h"
#include "kernel/init.h"
#include "kernel/signal.h"
#include "kernel/task.h"

static const char *const kResolverConfiguration =
    "nameserver 1.1.1.1\n"
    "nameserver 8.8.8.8\n";

@class CommandWorkspaceNativeRuntime;

@interface CommandWorkspaceNativeRuntime (NativeBridgeInternals)
- (void)receiveOutput:(const void *)bytes length:(size_t)length;
- (void)receiveExitForPID:(pid_t)pid code:(int)code;
@end

static __thread __unsafe_unretained CommandWorkspaceNativeRuntime *gCreatingRuntime;
static struct task *gInitTask;
static BOOL gKernelPreparationAttempted;
static NSInteger gKernelPreparationResult;
static NSString *gPreparedRootPath;
static NSString *gPreparedHomePath;
static NSString *gPreparedManagedToolsPath;

static dispatch_queue_t nativeCoreQueue(void) {
    static dispatch_queue_t queue;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        queue = dispatch_queue_create(
            "dev.pankajsingh.commandworkspace.guest",
            DISPATCH_QUEUE_SERIAL
        );
    });
    return queue;
}

static NSMutableDictionary<NSNumber *, CommandWorkspaceNativeRuntime *> *nativeRuntimesByPID(void) {
    static NSMutableDictionary<NSNumber *, CommandWorkspaceNativeRuntime *> *runtimes;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{
        runtimes = [NSMutableDictionary dictionary];
    });
    return runtimes;
}

static int nativeTTYInit(struct tty *tty) {
    tty->data = (__bridge void *)gCreatingRuntime;
    return 0;
}

static int nativeTTYWrite(struct tty *tty, const void *bytes, size_t length, bool blocking) {
    (void)blocking;
    CommandWorkspaceNativeRuntime *runtime = (__bridge CommandWorkspaceNativeRuntime *)tty->data;
    if (runtime == nil || length == 0)
        return (int)length;

    [runtime receiveOutput:bytes length:length];
    return (int)length;
}

static void nativeTTYCleanup(struct tty *tty) {
    tty->data = NULL;
}

static const struct tty_driver_ops nativeTTYOps = {
    .init = nativeTTYInit,
    .write = nativeTTYWrite,
    .cleanup = nativeTTYCleanup,
};

static void nativeConfigureShellTTY(struct tty *master) {
    lock(&master->lock);
    master->termios.lflags &= ~(ECHO_ | ECHOE_ | ECHOK_ | ECHOKE_ | ECHOCTL_);
    unlock(&master->lock);
}

static struct tty_driver nativeTTYDriver = {
    .ops = &nativeTTYOps,
};

static void nativeExitHook(struct task *task, int code) {
    pid_t pid = task->pid;
    dispatch_async(nativeCoreQueue(), ^{
        CommandWorkspaceNativeRuntime *runtime = nativeRuntimesByPID()[@(pid)];
        if (runtime != nil)
            [runtime receiveExitForPID:pid code:code];
    });
}

static NSInteger nativeExitStatus(int code) {
    if ((code & 0x7f) == 0)
        return (code >> 8) & 0xff;
    return 128 + (code & 0x7f);
}

static dword_t nativeSignalProcessGroup(
    struct task *kernelTask,
    pid_t pid,
    dword_t signalNumber
) {
    // `current` is thread-local in iSH. A serial dispatch queue preserves
    // ordering, but GCD may execute a delayed block on another worker thread.
    current = kernelTask;
    return sys_kill(-pid, signalNumber);
}

static int writeGuestResolver(NSString *rootPath) {
    NSString *resolverPath = [[rootPath stringByAppendingPathComponent:@"data"]
        stringByAppendingPathComponent:@"etc/resolv.conf"];
    NSData *resolver = [NSData dataWithBytes:kResolverConfiguration
                                      length:strlen(kResolverConfiguration)];
    if (![resolver writeToFile:resolverPath options:NSDataWritingAtomic error:nil])
        return -_EIO;
    return 0;
}

static int appendCString(NSMutableData *data, NSString *value) {
    NSData *encoded = [value dataUsingEncoding:NSUTF8StringEncoding];
    if (encoded == nil)
        return -_EINVAL;
    [data appendData:encoded];
    uint8_t nul = 0;
    [data appendBytes:&nul length:sizeof(nul)];
    return 0;
}

static int resolveGuestCommand(NSString *command, char *resolved, size_t capacity) {
    const char *name = command.fileSystemRepresentation;
    if (name[0] == '/') {
        if (strlcpy(resolved, name, capacity) >= capacity)
            return -_ENAMETOOLONG;
        return 0;
    }

    static const char *const searchPath[] = {
        "/usr/local/sbin",
        "/usr/local/bin",
        "/usr/sbin",
        "/usr/bin",
        "/sbin",
        "/bin",
    };
    for (size_t i = 0; i < sizeof(searchPath) / sizeof(searchPath[0]); i++) {
        int written = snprintf(resolved, capacity, "%s/%s", searchPath[i], name);
        if (written < 0 || (size_t)written >= capacity)
            return -_ENAMETOOLONG;
        struct fd *fd = generic_open(resolved, O_RDONLY_, 0);
        if (!IS_ERR(fd)) {
            fd_close(fd);
            return 0;
        }
    }
    return -_ENOENT;
}

@interface CommandWorkspaceNativeRuntime () {
    dispatch_queue_t _coreQueue;
    dispatch_queue_t _callbackQueue;
    NSString *_rootPath;
    NSString *_homePath;
    NSString *_managedToolsPath;
    CommandWorkspaceNativeOutputHandler _outputHandler;
    CommandWorkspaceNativeExitHandler _exitHandler;
    struct task *_initTask;
    struct task *_activeTask;
    struct tty *_activeTTY;
    pid_t _activePID;
    uint64_t _activeGeneration;
    BOOL _ready;
    BOOL _running;
}

- (NSInteger)prepareSharedKernelOnQueue;

@end

@implementation CommandWorkspaceNativeRuntime

- (instancetype)initWithRootPath:(NSString *)rootPath
                         homePath:(NSString *)homePath
                 managedToolsPath:(NSString *)managedToolsPath
                           output:(CommandWorkspaceNativeOutputHandler)output
                             exit:(CommandWorkspaceNativeExitHandler)exit {
    self = [super init];
    if (self) {
        _rootPath = [rootPath copy];
        _homePath = [homePath copy];
        _managedToolsPath = [managedToolsPath copy];
        _outputHandler = [output copy];
        _exitHandler = [exit copy];
        _coreQueue = nativeCoreQueue();
        _callbackQueue = dispatch_queue_create("dev.pankajsingh.commandworkspace.callbacks", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (BOOL)isReady {
    __block BOOL value;
    dispatch_sync(_coreQueue, ^{
        value = self->_ready;
    });
    return value;
}

- (BOOL)isRunning {
    __block BOOL value;
    dispatch_sync(_coreQueue, ^{
        value = self->_running;
    });
    return value;
}

- (NSInteger)prepare {
    __block NSInteger result = 0;
    dispatch_sync(_coreQueue, ^{
        if (self->_ready)
            return;

        if (gKernelPreparationAttempted) {
            BOOL pathsMatch = [gPreparedRootPath isEqualToString:self->_rootPath]
                && [gPreparedHomePath isEqualToString:self->_homePath]
                && [gPreparedManagedToolsPath isEqualToString:self->_managedToolsPath];
            if (gKernelPreparationResult == 0 && pathsMatch) {
                self->_initTask = gInitTask;
                self->_ready = YES;
                return;
            }
            result = gKernelPreparationResult != 0
                ? gKernelPreparationResult
                : -_EBUSY;
            return;
        }

        gKernelPreparationAttempted = YES;
        gPreparedRootPath = [self->_rootPath copy];
        gPreparedHomePath = [self->_homePath copy];
        gPreparedManagedToolsPath = [self->_managedToolsPath copy];
        result = [self prepareSharedKernelOnQueue];
        gKernelPreparationResult = result;
        if (result == 0) {
            gInitTask = self->_initTask;
            self->_ready = YES;
        }
    });
    return result;
}

- (NSInteger)prepareSharedKernelOnQueue {
    int err = writeGuestResolver(_rootPath);
    if (err < 0)
        return err;

    NSString *dataPath = [_rootPath stringByAppendingPathComponent:@"data"];
    err = mount_root(&fakefs, dataPath.fileSystemRepresentation);
    if (err < 0)
        return err;

    err = do_mount(&realfs,
                   _homePath.fileSystemRepresentation,
                   "/home/workspace",
                   "",
                   0);
    if (err < 0)
        return err;

    err = do_mount(&commandworkspace_readonlyfs,
                   _managedToolsPath.fileSystemRepresentation,
                   "/opt/commandworkspace",
                   "",
                   MS_READONLY_ | MS_NOSUID_ | MS_NODEV_ | MS_LOCKED_);
    if (err < 0)
        return err;

    err = become_first_process();
    if (err < 0)
        return err;
    _initTask = current;
    exit_hook = nativeExitHook;
    tty_drivers[TTY_CONSOLE_MAJOR] = &nativeTTYDriver;
    set_console_device(TTY_CONSOLE_MAJOR, 1);

    create_some_device_nodes();
    err = do_mount(&procfs, "proc", "/proc", "", 0);
    if (err < 0 && err != -_EBUSY)
        return err;
    err = do_mount(&devptsfs, "devpts", "/dev/pts", "", 0);
    if (err < 0 && err != -_EBUSY)
        return err;

    current = _initTask;
    return 0;
}

- (NSInteger)startCommand:(NSString *)command
               environment:(NSDictionary<NSString *, NSString *> *)environment {
    __block NSInteger result = 0;
    dispatch_sync(_coreQueue, ^{
        if (!self->_ready) {
            result = -_EINVAL;
            return;
        }
        if (self->_running) {
            result = -_EBUSY;
            return;
        }

        current = self->_initTask;
        char resolved[PATH_MAX];
        NSString *shell = @"/bin/sh";
        int err = resolveGuestCommand(shell, resolved, sizeof(resolved));
        if (err < 0) {
            result = err;
            return;
        }

        gCreatingRuntime = self;
        struct tty *tty = pty_open_fake(&nativeTTYDriver);
        gCreatingRuntime = nil;
        if (IS_ERR(tty)) {
            result = PTR_ERR(tty);
            return;
        }
        nativeConfigureShellTTY(tty);

        err = become_new_init_child();
        if (err < 0) {
            result = err;
            lock(&ttys_lock);
            tty_release(tty);
            unlock(&ttys_lock);
            current = self->_initTask;
            return;
        }

        self->_activeTask = current;
        self->_activePID = current->pid;
        self->_activeTTY = tty; // Keep one reference for input and resize.

        NSString *stdioPath = [NSString stringWithFormat:@"/dev/pts/%d", tty->num];
        err = create_stdio(stdioPath.fileSystemRepresentation,
                           TTY_PSEUDO_SLAVE_MAJOR,
                           tty->num);
        if (err < 0) {
            result = err;
            current = self->_initTask;
            return;
        }

        struct fd *home = generic_open("/home/workspace", O_RDONLY_, 0);
        if (IS_ERR(home))
            home = generic_open("/root", O_RDONLY_, 0);
        if (!IS_ERR(home))
            fs_chdir(current->fs, home);

        NSMutableData *argv = [NSMutableData data];
        appendCString(argv, shell);
        appendCString(argv, @"-c");
        appendCString(argv, command);
        uint8_t nul = 0;
        [argv appendBytes:&nul length:sizeof(nul)];

        NSMutableDictionary<NSString *, NSString *> *merged = [environment mutableCopy];
        if (merged[@"HOME"] == nil)
            merged[@"HOME"] = @"/home/workspace";
        if (merged[@"PATH"] == nil)
            merged[@"PATH"] = @"/opt/commandworkspace/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin";
        if (merged[@"TERM"] == nil)
            merged[@"TERM"] = @"xterm-256color";
        if (merged[@"TMPDIR"] == nil)
            merged[@"TMPDIR"] = @"/tmp";

        NSMutableData *envp = [NSMutableData data];
        for (NSString *key in [[merged allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
            NSString *entry = [NSString stringWithFormat:@"%@=%@", key, merged[key]];
            appendCString(envp, entry);
        }
        [envp appendBytes:&nul length:sizeof(nul)];

        err = do_execve(resolved, 3, argv.bytes, envp.bytes);
        if (err < 0) {
            result = err;
            current = self->_initTask;
            return;
        }

        self->_running = YES;
        self->_activeGeneration += 1;
        nativeRuntimesByPID()[@(self->_activePID)] = self;
        task_start(current);
        current = self->_initTask;
    });
    return result;
}

- (NSInteger)startShellAtPath:(NSString *)shellPath
               withEnvironment:(NSDictionary<NSString *, NSString *> *)environment {
    NSMutableDictionary<NSString *, NSString *> *shellEnvironment = [environment mutableCopy];
    shellEnvironment[@"PS1"] = @"";
    NSString *script =
        @"printf \"__CW_READY__\\n\"; "
         "while IFS= read -r line; do "
             "case \"$line\" in "
                 "__CW_EXEC_*) "
                     "frame=${line#__CW_EXEC_}; "
                     "token=${frame%% *}; "
                     "eval \"${frame#* }\"; "
                     "status=$?; "
                     "printf \"\\n__CW_DONE_%s:%s\\t%s\\n\" \"$token\" \"$status\" \"$PWD\";; "
                 "*) eval \"$line\";; "
             "esac; "
         "done";
    NSString *command = [NSString stringWithFormat:@"exec %@ -c '%@'", shellPath, script];
    return [self startCommand:command environment:shellEnvironment];
}

- (void)sendInput:(NSData *)input {
    if (input.length == 0)
        return;
    dispatch_async(_coreQueue, ^{
        if (!self->_running || self->_activeTTY == NULL)
            return;
        // iSH's kernel helpers use the thread-local `current` task. The
        // dispatch worker is not the guest task thread, so establish the
        // host-side kernel context before touching the guest tty.
        current = self->_initTask;
        tty_input(self->_activeTTY, input.bytes, input.length, false);
    });
}

- (void)resizeColumns:(NSInteger)columns rows:(NSInteger)rows {
    dispatch_async(_coreQueue, ^{
        if (!self->_running || self->_activeTTY == NULL)
            return;
        current = self->_initTask;
        lock(&self->_activeTTY->lock);
        tty_set_winsize(self->_activeTTY, (struct winsize_){
            .row = (word_t)MAX(0, rows),
            .col = (word_t)MAX(0, columns),
        });
        unlock(&self->_activeTTY->lock);
    });
}

- (void)stop {
    dispatch_async(_coreQueue, ^{
        if (!self->_running || self->_activePID <= 0)
            return;
        pid_t pid = self->_activePID;
        uint64_t generation = self->_activeGeneration;
        // The shell is the session and process-group leader. Signal the whole
        // foreground group so an external command cannot outlive its shell.
        nativeSignalProcessGroup(self->_initTask, pid, SIGINT_);
        dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(NSEC_PER_SEC / 2)),
                       self->_coreQueue, ^{
            if (self->_running
                && self->_activePID == pid
                && self->_activeGeneration == generation) {
                nativeSignalProcessGroup(self->_initTask, pid, SIGKILL_);
            }
        });
    });
}

- (void)receiveOutput:(const void *)bytes length:(size_t)length {
    NSData *data = [NSData dataWithBytes:bytes length:length];
    dispatch_async(_callbackQueue, ^{
        self->_outputHandler(data);
    });
}

- (void)receiveExitForPID:(pid_t)pid code:(int)code {
    NSInteger status = nativeExitStatus(code);
    dispatch_async(_coreQueue, ^{
        if (!self->_running || self->_activePID != pid)
            return;
        [nativeRuntimesByPID() removeObjectForKey:@(pid)];
        self->_running = NO;
        self->_activeTask = NULL;
        self->_activePID = 0;
        struct tty *tty = self->_activeTTY;
        self->_activeTTY = NULL;
        if (tty != NULL) {
            lock(&ttys_lock);
            tty_release(tty);
            unlock(&ttys_lock);
        }
        dispatch_async(self->_callbackQueue, ^{
            self->_exitHandler(status);
        });
    });
}

@end
