#import "CommandWorkspaceNativeIOSRuntime.h"

#import <NativeIOSSystemCore/NativeIOSSystemCore.h>

#include <errno.h>
#include <fcntl.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static const char *const kGuestHomePath = "/home/workspace";

@interface CommandWorkspaceNativeIOSRuntime () {
    dispatch_queue_t _queue;
    dispatch_queue_t _callbackQueue;
    NSString *_homePath;
    char *_sessionIdentifier;
    CommandWorkspaceNativeIOSOutputHandler _outputHandler;
    CommandWorkspaceNativeIOSExitHandler _exitHandler;
    BOOL _ready;
    BOOL _running;
}

- (NSInteger)prepareOnQueue;
- (void)runCommand:(NSString *)command atDirectory:(NSString *)directory;
- (void)readPipe:(int)fileDescriptor
         isError:(BOOL)isError
           group:(dispatch_group_t)group;
- (NSData *)translatedOutput:(NSData *)data;

@end

static int configurePipe(int pipeFDs[2]) {
    if (pipe(pipeFDs) != 0)
        return -errno;

    // A command that is interrupted must not turn a late write into a
    // process-wide SIGPIPE. The readers still observe EOF normally.
#ifdef F_SETNOSIGPIPE
    (void)fcntl(pipeFDs[0], F_SETNOSIGPIPE);
    (void)fcntl(pipeFDs[1], F_SETNOSIGPIPE);
#endif
    return 0;
}

static void closeIfOpen(int *fileDescriptor) {
    if (*fileDescriptor >= 0) {
        close(*fileDescriptor);
        *fileDescriptor = -1;
    }
}

@implementation CommandWorkspaceNativeIOSRuntime

- (instancetype)initWithHomePath:(NSString *)homePath
               sessionIdentifier:(NSString *)sessionIdentifier
                           output:(CommandWorkspaceNativeIOSOutputHandler)output
                             exit:(CommandWorkspaceNativeIOSExitHandler)exit {
    self = [super init];
    if (self) {
        _homePath = [homePath copy];
        _sessionIdentifier = strdup(sessionIdentifier.UTF8String);
        _outputHandler = [output copy];
        _exitHandler = [exit copy];
        _queue = dispatch_queue_create("dev.pankajsingh.commandworkspace.native-ios", DISPATCH_QUEUE_SERIAL);
        _callbackQueue = dispatch_queue_create("dev.pankajsingh.commandworkspace.native-ios-callbacks", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)dealloc {
    if (_sessionIdentifier != NULL)
        free(_sessionIdentifier);
}

- (BOOL)isReady {
    __block BOOL value = NO;
    dispatch_sync(_queue, ^{
        value = self->_ready;
    });
    return value;
}

- (BOOL)isRunning {
    __block BOOL value = NO;
    dispatch_sync(_queue, ^{
        value = self->_running;
    });
    return value;
}

- (NSInteger)prepare {
    __block NSInteger result = 0;
    dispatch_sync(_queue, ^{
        result = [self prepareOnQueue];
    });
    return result;
}

- (NSInteger)prepareOnQueue {
    if (_ready)
        return 0;

    BOOL isDirectory = NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:_homePath isDirectory:&isDirectory] || !isDirectory)
        return -ENOTDIR;

    // A test sandbox or removed Files-provider directory can leave the process
    // current directory without a resolvable path. ios_system snapshots that
    // path while creating a session, so establish the durable Home first.
    if (![[NSFileManager defaultManager] changeCurrentDirectoryPath:_homePath])
        return -EACCES;

    ios_switchSession(_sessionIdentifier);
    if (ios_setMiniRoot([_homePath stringByStandardizingPath]) == 0)
        return -EACCES;

    // ios_system maintains a process-local environment. This provider is
    // serialized, so keep HOME/PWD aligned with the native session and let
    // the Swift boundary translate the physical prefix back to guest paths.
    (void)setenv("HOME", _homePath.fileSystemRepresentation, 1);
    (void)setenv("PWD", _homePath.fileSystemRepresentation, 1);
    initializeEnvironment();
    _ready = YES;
    return 0;
}

- (BOOL)canExecute:(NSString *)commandName {
    if (commandName.length == 0)
        return NO;

    __block BOOL result = NO;
    dispatch_sync(_queue, ^{
        if ([self prepareOnQueue] == 0)
            result = ios_executable(commandName.fileSystemRepresentation) != 0;
    });
    return result;
}

- (NSInteger)startCommand:(NSString *)command atDirectory:(NSString *)directory {
    if (command.length == 0 || directory.length == 0)
        return -EINVAL;

    __block NSInteger result = 0;
    dispatch_sync(_queue, ^{
        result = [self prepareOnQueue];
        if (result != 0)
            return;
        if (self->_running) {
            result = -EBUSY;
            return;
        }

        NSString *homePrefix = [self->_homePath stringByAppendingString:@"/"];
        NSString *standardDirectory = [directory stringByStandardizingPath];
        NSString *standardHome = [self->_homePath stringByStandardizingPath];
        if (![standardDirectory isEqualToString:standardHome] && ![standardDirectory hasPrefix:homePrefix]) {
            result = -EACCES;
            return;
        }

        self->_running = YES;
        dispatch_async(self->_queue, ^{
            [self runCommand:command atDirectory:standardDirectory];
        });
    });
    return result;
}

- (void)runCommand:(NSString *)command atDirectory:(NSString *)directory {
    int outputPipe[2] = {-1, -1};
    int errorPipe[2] = {-1, -1};
    int setupResult = configurePipe(outputPipe);
    if (setupResult == 0)
        setupResult = configurePipe(errorPipe);

    if (setupResult != 0) {
        closeIfOpen(&outputPipe[0]);
        closeIfOpen(&outputPipe[1]);
        closeIfOpen(&errorPipe[0]);
        closeIfOpen(&errorPipe[1]);
        _running = NO;
        dispatch_async(_callbackQueue, ^{
            if (self->_exitHandler != nil)
                self->_exitHandler(setupResult, directory);
        });
        return;
    }

    FILE *input = fopen("/dev/null", "r");
    FILE *output = fdopen(outputPipe[1], "w");
    FILE *error = fdopen(errorPipe[1], "w");
    outputPipe[1] = -1;
    errorPipe[1] = -1;

    if (input == NULL || output == NULL || error == NULL) {
        if (input != NULL)
            fclose(input);
        if (output != NULL)
            fclose(output);
        if (error != NULL)
            fclose(error);
        closeIfOpen(&outputPipe[0]);
        closeIfOpen(&outputPipe[1]);
        closeIfOpen(&errorPipe[0]);
        closeIfOpen(&errorPipe[1]);
        _running = NO;
        NSInteger status = -errno;
        dispatch_async(_callbackQueue, ^{
            if (self->_exitHandler != nil)
                self->_exitHandler(status, directory);
        });
        return;
    }

    setvbuf(output, NULL, _IONBF, 0);
    setvbuf(error, NULL, _IONBF, 0);

    dispatch_group_t readers = dispatch_group_create();
    [self readPipe:outputPipe[0] isError:NO group:readers];
    [self readPipe:errorPipe[0] isError:YES group:readers];
    outputPipe[0] = -1;
    errorPipe[0] = -1;

    ios_switchSession(_sessionIdentifier);
    ios_setDirectoryURL([NSURL fileURLWithPath:directory isDirectory:YES]);
    ios_setStreams(input, output, error);

    // ios_system's command workers copy these streams into their own TLS.
    // Clearing the caller's TLS avoids reusing a FILE* closed by the previous
    // command on this serial queue.
    thread_stdin = NULL;
    thread_stdout = NULL;
    thread_stderr = NULL;
    thread_context = NULL;
    joinMainThread = true;

    NSInteger status = ios_system(command.fileSystemRepresentation);
    fflush(output);
    fflush(error);
    fclose(output);
    fclose(error);
    fclose(input);
    thread_stdin = NULL;
    thread_stdout = NULL;
    thread_stderr = NULL;
    thread_context = NULL;

    NSString *workingDirectory = ios_getLogicalPWD(_sessionIdentifier) ?: directory;
    _running = NO;
    dispatch_group_notify(readers, _callbackQueue, ^{
        if (self->_exitHandler != nil)
            self->_exitHandler(status, workingDirectory);
    });
}

- (void)readPipe:(int)fileDescriptor
         isError:(BOOL)isError
           group:(dispatch_group_t)group {
    dispatch_group_enter(group);
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        uint8_t buffer[16 * 1024];
        ssize_t count;
        while ((count = read(fileDescriptor, buffer, sizeof(buffer))) > 0) {
            NSData *data = [NSData dataWithBytes:buffer length:(NSUInteger)count];
            NSData *translated = [self translatedOutput:data];
            dispatch_async(self->_callbackQueue, ^{
                if (self->_outputHandler != nil)
                    self->_outputHandler(translated, isError);
            });
        }
        close(fileDescriptor);
        dispatch_group_leave(group);
    });
}

- (NSData *)translatedOutput:(NSData *)data {
    NSString *text = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if (text == nil)
        return data;
    NSString *translated = [text stringByReplacingOccurrencesOfString:_homePath
                                                            withString:[NSString stringWithUTF8String:kGuestHomePath]];
    if ([translated isEqualToString:text])
        return data;
    return [translated dataUsingEncoding:NSUTF8StringEncoding];
}

- (void)interrupt {
    // ios_kill is intentionally called from the caller's thread: dispatching
    // this onto the provider queue would wait behind the command being killed.
    // ios_system resolves the active command through thread-local session
    // state, so select this provider's session on the interrupting thread too.
    ios_switchSession(_sessionIdentifier);
    (void)ios_kill();
}

@end
