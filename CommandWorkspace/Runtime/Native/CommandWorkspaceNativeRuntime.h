#import <Foundation/Foundation.h>
#import "CommandWorkspaceNativeIOSRuntime.h"
#import "CommandWorkspaceEmbeddedPythonRuntime.h"

NS_ASSUME_NONNULL_BEGIN

typedef void (^CommandWorkspaceNativeOutputHandler)(NSData *data);
typedef void (^CommandWorkspaceNativeExitHandler)(NSInteger status);

/// Owns the app's narrow boundary to the embedded Linux-compatibility core.
/// The core is intentionally not exposed to Swift.
@interface CommandWorkspaceNativeRuntime : NSObject

- (instancetype)initWithRootPath:(NSString *)rootPath
                         homePath:(NSString *)homePath
                 managedToolsPath:(NSString *)managedToolsPath
                           output:(CommandWorkspaceNativeOutputHandler)output
                             exit:(CommandWorkspaceNativeExitHandler)exit NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

/// Prepares the fake filesystem, kernel state, device nodes, and guest DNS.
/// Returns zero on success or a negative embedded errno.
- (NSInteger)prepare;

/// Starts `/bin/sh -c <command>` in a fresh guest process.
/// Returns zero on success or a negative embedded errno.
- (NSInteger)startCommand:(NSString *)command
               environment:(NSDictionary<NSString *, NSString *> *)environment;

/// Starts one interactive shell session whose stdin remains attached to the
/// guest PTY. The path must identify a bundled guest shell. Commands sent
/// through sendInput: share shell state.
/// Returns zero on success or a negative embedded errno.
- (NSInteger)startShellAtPath:(NSString *)shellPath
               withEnvironment:(NSDictionary<NSString *, NSString *> *)environment;

- (void)sendInput:(NSData *)input;
- (void)resizeColumns:(NSInteger)columns rows:(NSInteger)rows;
- (void)stop;

@property (nonatomic, readonly, getter=isReady) BOOL ready;
@property (nonatomic, readonly, getter=isRunning) BOOL running;

@end

NS_ASSUME_NONNULL_END
