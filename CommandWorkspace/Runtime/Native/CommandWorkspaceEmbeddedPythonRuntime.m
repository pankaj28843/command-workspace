#import "CommandWorkspaceEmbeddedPythonRuntime.h"

#import <Python/Python.h>
#include <errno.h>
#include <fcntl.h>
#include <signal.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

static const char *const kPythonVersion = "3.14";
static CommandWorkspaceEmbeddedPythonRuntime *gActivePythonRuntime;
static BOOL gPythonInitializationAttempted;
static NSInteger gPythonInitializationResult;

static BOOL reservePythonRuntime(CommandWorkspaceEmbeddedPythonRuntime *runtime) {
    @synchronized ([CommandWorkspaceEmbeddedPythonRuntime class]) {
        if (gActivePythonRuntime != nil)
            return NO;
        gActivePythonRuntime = runtime;
        return YES;
    }
}

static void releasePythonRuntime(CommandWorkspaceEmbeddedPythonRuntime *runtime) {
    @synchronized ([CommandWorkspaceEmbeddedPythonRuntime class]) {
        if (gActivePythonRuntime == runtime)
            gActivePythonRuntime = nil;
    }
}

@interface CommandWorkspaceEmbeddedPythonRuntime () {
    dispatch_queue_t _queue;
    dispatch_queue_t _callbackQueue;
    NSString *_homePath;
    NSString *_packageRoot;
    CommandWorkspaceEmbeddedPythonOutputHandler _outputHandler;
    CommandWorkspaceEmbeddedPythonExitHandler _exitHandler;
    BOOL _ready;
    BOOL _running;
}

- (NSInteger)prepareOnQueue;
- (void)runArguments:(NSArray<NSString *> *)arguments
        atDirectory:(NSString *)directory
          activeSite:(NSString * _Nullable)activeSite
       installTarget:(NSString * _Nullable)installTarget;
- (void)readPipe:(int)fileDescriptor
         isError:(BOOL)isError
           group:(dispatch_group_t)group;

@end

static int configurePipe(int pipeFDs[2]) {
    if (pipe(pipeFDs) != 0)
        return -errno;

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

static void restoreEnvironmentValue(const char *name, NSString * _Nullable value) {
    if (value == nil)
        unsetenv(name);
    else
        setenv(name, value.fileSystemRepresentation, 1);
}

static NSString *pythonStringLiteral(NSString *value) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:value
                                                     options:NSJSONWritingFragmentsAllowed
                                                       error:nil];
    NSString *literal = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"\"\"";
    return [literal stringByReplacingOccurrencesOfString:@"\\/" withString:@"/"];
}

static NSString *pythonArrayLiteral(NSArray<NSString *> *values) {
    NSData *data = [NSJSONSerialization dataWithJSONObject:values options:0 error:nil];
    NSString *literal = [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding] ?: @"[]";
    return [literal stringByReplacingOccurrencesOfString:@"\\/" withString:@"/"];
}

static BOOL isPythonExecutable(NSString *name) {
    return [name isEqualToString:@"python"] ||
        [name isEqualToString:@"python3"] ||
        [name isEqualToString:@"python3.14"];
}

static BOOL isPipExecutable(NSString *name) {
    return [name isEqualToString:@"pip"] ||
        [name isEqualToString:@"pip3"] ||
        [name isEqualToString:@"pip3.14"];
}

static BOOL hasShellOperator(NSArray<NSString *> *arguments) {
    NSCharacterSet *operators = [NSCharacterSet characterSetWithCharactersInString:@"\n\r|;&><`"];
    for (NSString *argument in arguments) {
        if ([argument rangeOfCharacterFromSet:operators].location != NSNotFound)
            return YES;
    }
    return NO;
}

static BOOL hasShellOperatorOutsidePythonSource(NSArray<NSString *> *arguments) {
    NSCharacterSet *operators = [NSCharacterSet characterSetWithCharactersInString:@"\n\r|;&><`"];
    BOOL isPythonCommand = arguments.count >= 3 &&
        isPythonExecutable(arguments.firstObject) &&
        [arguments[1] isEqualToString:@"-c"];
    for (NSUInteger index = 0; index < arguments.count; index++) {
        // The source argument is compiled directly by CPython; its Python
        // punctuation is not shell syntax and must remain available.
        if (isPythonCommand && index == 2)
            continue;
        NSString *argument = arguments[index];
        if ([argument rangeOfCharacterFromSet:operators].location != NSNotFound)
            return YES;
    }
    return NO;
}

static BOOL isPipInvocation(NSArray<NSString *> *arguments) {
    if (arguments.count == 0)
        return NO;
    NSString *executable = arguments.firstObject;
    if (isPipExecutable(executable))
        return YES;
    return isPythonExecutable(executable) && arguments.count >= 3 &&
        [arguments[1] isEqualToString:@"-m"] && [arguments[2] isEqualToString:@"pip"];
}

static NSArray<NSString *> *normalizedPythonArgv(NSArray<NSString *> *arguments) {
    if (arguments.count == 0)
        return @[];

    NSString *executable = arguments.firstObject;
    if (isPipExecutable(executable))
        return arguments;

    if (isPythonExecutable(executable) && arguments.count >= 3 &&
        [arguments[1] isEqualToString:@"-m"] && [arguments[2] isEqualToString:@"pip"]) {
        return [@[ @"pip" ] arrayByAddingObjectsFromArray:
            [arguments subarrayWithRange:NSMakeRange(3, arguments.count - 3)]];
    }

    if (isPythonExecutable(executable) && arguments.count >= 2 &&
        [arguments[1] isEqualToString:@"-c"]) {
        return [@[ @"-c" ] arrayByAddingObjectsFromArray:
            [arguments subarrayWithRange:NSMakeRange(3, arguments.count - 3)]];
    }

    if (isPythonExecutable(executable) && arguments.count >= 3 &&
        [arguments[1] isEqualToString:@"-m"]) {
        return [@[ arguments[2] ] arrayByAddingObjectsFromArray:
            [arguments subarrayWithRange:NSMakeRange(3, arguments.count - 3)]];
    }

    return @[];
}

static NSArray<NSString *> *stagedPipArgv(NSArray<NSString *> *arguments,
                                          NSString *installTarget) {
    if (installTarget.length == 0)
        return arguments;

    NSUInteger installIndex = [arguments indexOfObject:@"install"];
    if (installIndex == NSNotFound)
        return arguments;

    NSMutableArray<NSString *> *result = [NSMutableArray arrayWithCapacity:arguments.count + 6];
    NSArray<NSString *> *prefix = [arguments subarrayWithRange:NSMakeRange(0, installIndex)];
    [result addObjectsFromArray:prefix];
    if (![result containsObject:@"--no-input"])
        [result addObject:@"--no-input"];
    if (![result containsObject:@"--disable-pip-version-check"])
        [result addObject:@"--disable-pip-version-check"];
    [result addObject:@"install"];
    [result addObjectsFromArray:@[
        @"--target", installTarget,
        @"--only-binary=:all:",
        @"--no-compile"
    ]];
    [result addObjectsFromArray:[arguments subarrayWithRange:
        NSMakeRange(installIndex + 1, arguments.count - installIndex - 1)]];
    return result;
}

static NSInteger statusFromSystemExit(void) {
    PyObject *type = NULL;
    PyObject *value = NULL;
    PyObject *traceback = NULL;
    PyErr_Fetch(&type, &value, &traceback);
    PyErr_NormalizeException(&type, &value, &traceback);

    NSInteger status = 1;
    if (value != NULL) {
        PyObject *code = PyObject_GetAttrString(value, "code");
        if (code == NULL || code == Py_None) {
            status = 0;
            PyErr_Clear();
        } else if (PyLong_Check(code)) {
            status = PyLong_AsLong(code);
            if (PyErr_Occurred()) {
                PyErr_Clear();
                status = 1;
            }
        }
        Py_XDECREF(code);
    }

    Py_XDECREF(type);
    Py_XDECREF(value);
    Py_XDECREF(traceback);
    return status;
}

static NSInteger evaluateSource(NSString *source) {
    PyObject *mainModule = PyImport_AddModule("__main__");
    if (mainModule == NULL)
        return 1;
    PyObject *globals = PyModule_GetDict(mainModule);
    if (globals == NULL)
        return 1;

    PyObject *code = Py_CompileStringExFlags(
        source.UTF8String,
        "<commandworkspace>",
        Py_file_input,
        NULL,
        -1
    );
    if (code == NULL) {
        if (PyErr_ExceptionMatches(PyExc_SystemExit))
            return statusFromSystemExit();
        PyErr_Print();
        return 1;
    }

    PyObject *result = PyEval_EvalCode(code, globals, globals);
    Py_DECREF(code);
    if (result != NULL) {
        Py_DECREF(result);
        return 0;
    }

    if (PyErr_ExceptionMatches(PyExc_SystemExit))
        return statusFromSystemExit();
    PyErr_Print();
    return 1;
}

@implementation CommandWorkspaceEmbeddedPythonRuntime

- (instancetype)initWithHomePath:(NSString *)homePath
                      packageRoot:(NSString *)packageRoot
                           output:(CommandWorkspaceEmbeddedPythonOutputHandler)output
                             exit:(CommandWorkspaceEmbeddedPythonExitHandler)exit {
    self = [super init];
    if (self) {
        _homePath = [homePath copy];
        _packageRoot = [packageRoot copy];
        _outputHandler = [output copy];
        _exitHandler = [exit copy];
        _queue = dispatch_queue_create("dev.pankajsingh.commandworkspace.python", DISPATCH_QUEUE_SERIAL);
        _callbackQueue = dispatch_queue_create("dev.pankajsingh.commandworkspace.python-callbacks", DISPATCH_QUEUE_SERIAL);
    }
    return self;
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

- (NSInteger)prepareOnQueue {
    if (_ready)
        return 0;
    if (gPythonInitializationAttempted) {
        if (gPythonInitializationResult == 0)
            _ready = YES;
        return gPythonInitializationResult;
    }

    gPythonInitializationAttempted = YES;

    NSString *pythonHome = [[NSBundle mainBundle] pathForResource:@"python" ofType:nil];
    if (pythonHome.length == 0) {
        NSLog(@"[CommandWorkspace Python] missing embedded Python home");
        gPythonInitializationResult = -ENOENT;
        return gPythonInitializationResult;
    }

    NSString *oldHome = [NSProcessInfo.processInfo.environment objectForKey:@"PYTHONHOME"];
    NSString *oldPath = [NSProcessInfo.processInfo.environment objectForKey:@"PYTHONPATH"];

    // The support bundle's platform-config directories are host-side cross-
    // compilation shims. This interpreter is already running on iOS, so
    // PYTHONHOME is sufficient and CPython supplies its native iOS platform
    // and subprocess behavior. Do not inherit a host/test-runner PYTHONPATH.
    setenv("PYTHONHOME", pythonHome.fileSystemRepresentation, 1);
    unsetenv("PYTHONPATH");
    Py_Initialize();
    restoreEnvironmentValue("PYTHONHOME", oldHome);
    restoreEnvironmentValue("PYTHONPATH", oldPath);

    if (!Py_IsInitialized()) {
        NSLog(@"[CommandWorkspace Python] initialization returned false");
        gPythonInitializationResult = -EFAULT;
        return gPythonInitializationResult;
    }

    // The command queue is not guaranteed to reuse the thread that initialized
    // Python. Release the initialization thread's GIL and acquire it around
    // each command instead.
    (void)PyEval_SaveThread();

    _ready = YES;
    gPythonInitializationResult = 0;
    return gPythonInitializationResult;
}

- (BOOL)canExecute:(NSArray<NSString *> *)arguments {
    if (arguments.count == 0)
        return NO;

    NSString *executable = arguments.firstObject;
    if (isPipExecutable(executable))
        return !hasShellOperator(arguments);

    if (!isPythonExecutable(executable))
        return NO;

    if (arguments.count == 1)
        return NO;
    if ([arguments[1] isEqualToString:@"-c"])
        return arguments.count >= 3 && !hasShellOperatorOutsidePythonSource(arguments);
    if (hasShellOperator(arguments))
        return NO;

    if ([arguments[1] isEqualToString:@"--version"] || [arguments[1] isEqualToString:@"-V"])
        return arguments.count == 2;
    if ([arguments[1] isEqualToString:@"-m"])
        return arguments.count >= 3;
    return NO;
}

- (NSInteger)startArguments:(NSArray<NSString *> *)arguments
                atDirectory:(NSString *)directory
                  activeSite:(NSString *)activeSite
               installTarget:(NSString *)installTarget {
    if (![self canExecute:arguments] || directory.length == 0)
        return -EINVAL;
    if (!reservePythonRuntime(self))
        return -EBUSY;

    __block NSInteger result = 0;
    dispatch_sync(_queue, ^{
        result = [self prepareOnQueue];
        if (result != 0)
            return;
        if (self->_running) {
            result = -EBUSY;
            return;
        }

        self->_running = YES;
        dispatch_async(self->_queue, ^{
            [self runArguments:arguments
                   atDirectory:directory
                     activeSite:activeSite
                  installTarget:installTarget];
        });
    });
    if (result != 0)
        releasePythonRuntime(self);
    return result;
}

- (void)runArguments:(NSArray<NSString *> *)arguments
        atDirectory:(NSString *)directory
          activeSite:(NSString *)activeSite
       installTarget:(NSString *)installTarget {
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
        releasePythonRuntime(self);
        dispatch_async(_callbackQueue, ^{
            if (self->_exitHandler != nil)
                self->_exitHandler(setupResult);
        });
        return;
    }

    dispatch_group_t readers = dispatch_group_create();
    [self readPipe:outputPipe[0] isError:NO group:readers];
    [self readPipe:errorPipe[0] isError:YES group:readers];
    outputPipe[0] = -1;
    errorPipe[0] = -1;

    BOOL pipInvocation = isPipInvocation(arguments);
    NSArray<NSString *> *normalizedArgv = normalizedPythonArgv(arguments);
    if (pipInvocation && installTarget.length > 0)
        normalizedArgv = stagedPipArgv(normalizedArgv, installTarget);
    NSString *source = nil;

    if (pipInvocation) {
        source = @"import importlib.util, pathlib, runpy, sys\n"
                  "if importlib.util.find_spec('pip') is None:\n"
                  "    wheel = next(pathlib.Path(__import__('ensurepip').__path__[0], '_bundled').glob('pip-*.whl'))\n"
                  "    sys.path.insert(0, str(wheel))\n"
                  "runpy.run_module('pip', run_name='__main__', alter_sys=True)\n";
    } else if (isPythonExecutable(arguments.firstObject) && arguments.count >= 2 &&
               ([arguments[1] isEqualToString:@"--version"] ||
                [arguments[1] isEqualToString:@"-V"])) {
        source = @"import sys\nprint(sys.version.split()[0])\n";
    } else if (isPythonExecutable(arguments.firstObject) && arguments.count >= 3 &&
               [arguments[1] isEqualToString:@"-c"]) {
        NSString *translated = [arguments[2] stringByReplacingOccurrencesOfString:@"/home/workspace"
                                                                         withString:_homePath];
        source = translated;
    } else if (isPythonExecutable(arguments.firstObject) && arguments.count >= 3 &&
               [arguments[1] isEqualToString:@"-m"]) {
        NSString *module = arguments[2];
        source = [NSString stringWithFormat:@"import runpy\nrunpy.run_module(%@, run_name='__main__', alter_sys=True)\n",
                  pythonStringLiteral(module)];
    }

    if (source == nil) {
        closeIfOpen(&outputPipe[1]);
        closeIfOpen(&errorPipe[1]);
        _running = NO;
        releasePythonRuntime(self);
        dispatch_group_notify(readers, _callbackQueue, ^{
            if (self->_exitHandler != nil)
                self->_exitHandler(2);
        });
        return;
    }

    NSString *cachePath = [_packageRoot stringByAppendingPathComponent:@"cache"];
    [[NSFileManager defaultManager] createDirectoryAtPath:cachePath
                               withIntermediateDirectories:YES
                                                attributes:nil
                                                     error:nil];
    NSString *pathEntries = [NSString stringWithFormat:@"%@:%@/lib/python%@",
                             [_packageRoot stringByAppendingPathComponent:@"cache"],
                             [[NSBundle mainBundle] pathForResource:@"python" ofType:nil] ?: @"",
                             [NSString stringWithUTF8String:kPythonVersion]];
    (void)pathEntries;

    NSString *pythonHome = [[NSBundle mainBundle] pathForResource:@"python" ofType:nil] ?: @"";
    NSString *activeStatement = activeSite.length > 0
        ? [NSString stringWithFormat:@"sys.path.insert(0, %@)\n",
           pythonStringLiteral(activeSite)]
        : @"";
    NSString *targetStatement = installTarget.length > 0
        ? [NSString stringWithFormat:@"sys.path.insert(0, %@)\n",
           pythonStringLiteral(installTarget)]
        : @"";
    NSString *setup = [NSString stringWithFormat:
        @"import os, sys\n"
         "sys.stdout = os.fdopen(%d, 'w', buffering=1, closefd=False)\n"
         "sys.stderr = os.fdopen(%d, 'w', buffering=1, closefd=False)\n"
         "sys.argv = %@\n"
         "os.chdir(%@)\n"
         "os.environ['HOME'] = %@\n"
         "os.environ['PYTHONUSERBASE'] = %@\n"
         "os.environ['PIP_CACHE_DIR'] = %@\n"
         "os.environ['PYTHONPATH'] = %@\n"
         "sys.dont_write_bytecode = True\n"
         "%@%@",
        outputPipe[1],
        errorPipe[1],
        pythonArrayLiteral(normalizedArgv),
        pythonStringLiteral(directory),
        pythonStringLiteral(_homePath),
        pythonStringLiteral(_packageRoot),
        pythonStringLiteral(cachePath),
        pythonStringLiteral([NSString stringWithFormat:@"%@/lib/python%@", pythonHome, [NSString stringWithUTF8String:kPythonVersion]]),
        activeStatement,
        targetStatement];

    PyGILState_STATE gilState = PyGILState_Ensure();
    NSInteger status = evaluateSource(setup);
    if (status == 0) {
        status = evaluateSource(source);
    }
    (void)evaluateSource(@"\ntry:\n    sys.stdout.flush()\n    sys.stderr.flush()\n    sys.stdout = sys.__stdout__\n    sys.stderr = sys.__stderr__\nexcept BaseException:\n    pass\n");
    PyGILState_Release(gilState);

    closeIfOpen(&outputPipe[1]);
    closeIfOpen(&errorPipe[1]);
    _running = NO;
    releasePythonRuntime(self);
    dispatch_group_notify(readers, _callbackQueue, ^{
        if (self->_exitHandler != nil)
            self->_exitHandler(status);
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
            dispatch_async(self->_callbackQueue, ^{
                if (self->_outputHandler != nil)
                    self->_outputHandler(data, isError);
            });
        }
        close(fileDescriptor);
        dispatch_group_leave(group);
    });
}

- (void)interrupt {
    // CPython has no safe arbitrary-thread cancellation primitive for all
    // extension code. Set its pending interrupt flag; long pure-Python work
    // observes it at bytecode checkpoints, while blocking native extensions
    // keep running until they return. There is deliberately no timeout.
    if (_running)
        PyErr_SetInterrupt();
}

@end
