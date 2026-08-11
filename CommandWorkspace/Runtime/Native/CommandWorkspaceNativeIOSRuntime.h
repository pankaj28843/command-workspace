#import <Foundation/Foundation.h>

NS_ASSUME_NONNULL_BEGIN

typedef void (^CommandWorkspaceNativeIOSOutputHandler)(NSData *data, BOOL isError);
typedef void (^CommandWorkspaceNativeIOSExitHandler)(NSInteger status, NSString *workingDirectory);

/// Serializes the small ARM64-native command lane around ios_system.
///
/// This object is deliberately a one-shot command provider. The embedded
/// Linux runtime remains responsible for shell state, package managers, and
/// arbitrary Linux programs; this lane is for commands that can use iOS
/// filesystem APIs without an ELF loader or emulation boundary.
@interface CommandWorkspaceNativeIOSRuntime : NSObject

- (instancetype)initWithHomePath:(NSString *)homePath
               sessionIdentifier:(NSString *)sessionIdentifier
                           output:(CommandWorkspaceNativeIOSOutputHandler)output
                             exit:(CommandWorkspaceNativeIOSExitHandler)exit NS_DESIGNATED_INITIALIZER;

- (instancetype)init NS_UNAVAILABLE;

/// Loads the command dictionary and establishes the native session root.
/// Returns zero on success or a negative Darwin errno.
- (NSInteger)prepare;

/// Returns whether the named command is present in the embedded native
/// command dictionary. The caller still decides whether the full command is
/// safe and representable in this lane.
- (BOOL)canExecute:(NSString *)commandName;

/// Starts one command in the supplied host directory. The directory must be
/// below the configured native home. Output is streamed without a command
/// timeout; completion is delivered through the exit handler.
- (NSInteger)startCommand:(NSString *)command atDirectory:(NSString *)directory;

- (void)interrupt;

@property (nonatomic, readonly, getter=isReady) BOOL ready;
@property (nonatomic, readonly, getter=isRunning) BOOL running;

@end

NS_ASSUME_NONNULL_END
