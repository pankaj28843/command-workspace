#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^CommandWorkspaceEmbeddedPythonOutputHandler)(NSData *data, BOOL isError);
typedef void (^CommandWorkspaceEmbeddedPythonExitHandler)(NSInteger status);

/// Embeds one ARM64 CPython interpreter in the app process. The Python
/// standard library and extension modules are app resources; user packages
/// are supplied by the Swift package store as a persistent Home path.
@interface CommandWorkspaceEmbeddedPythonRuntime : NSObject

- (instancetype)initWithHomePath:(NSString *)homePath
                      packageRoot:(NSString *)packageRoot
                           output:(CommandWorkspaceEmbeddedPythonOutputHandler)output
                             exit:(CommandWorkspaceEmbeddedPythonExitHandler)exit NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

- (BOOL)canExecute:(NSArray<NSString *> *)arguments;

/// Starts one Python or pip invocation. `activeSite` is the last committed
/// package release. `installTarget`, when present, is a fresh staging
/// directory and is appended as pip's --target destination.
- (NSInteger)startArguments:(NSArray<NSString *> *)arguments
                atDirectory:(NSString *)directory
                  activeSite:(nullable NSString *)activeSite
               installTarget:(nullable NSString *)installTarget;

- (void)interrupt;

@property (nonatomic, readonly, getter=isReady) BOOL ready;
@property (nonatomic, readonly, getter=isRunning) BOOL running;

@end

NS_ASSUME_NONNULL_END
