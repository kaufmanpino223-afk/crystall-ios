#include <dirent.h>
#include <dlfcn.h>
#include <os/proc.h>
#include <errno.h>
#include <execinfo.h>
#include <pthread.h>
#include <signal.h>
#include <libgen.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "utils.h"

#import "ios_uikit_bridge.h"
#import "JavaLauncher.h"
#import "LauncherPreferences.h"
#import "MinecraftOptionUtils.h"
#import "PLLogOutputView.h"
#import "PLProfiles.h"

#define fm NSFileManager.defaultManager

extern char **environ;

BOOL validateVirtualMemorySpace(size_t size) {
    size <<= 20; // convert to MB
    void *map = mmap(0, size, PROT_READ | PROT_WRITE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    // check if process successfully maps and unmaps a contiguous range
    if(map == MAP_FAILED || munmap(map, size) != 0)
        return NO;
    return YES;
}

// Native code that gives up (an uncaught C++ exception such as std::bad_alloc, a failed assertion)
// ends the app with abort(): before that, write which thread it was and the native call stack to
// the log, so a crash inside the renderer or the shader libraries shows where it happened.
static void logAbort(int sig) {
    char threadName[64] = {0};
    pthread_getname_np(pthread_self(), threadName, sizeof(threadName));
    dprintf(STDERR_FILENO, "[Crash] abort() on thread \"%s\", native call stack:\n", threadName);
    void *frames[64];
    int count = backtrace(frames, 64);
    backtrace_symbols_fd(frames, count, STDERR_FILENO);
    signal(SIGABRT, SIG_DFL);
    raise(SIGABRT);
}

// How much address space the app can still reserve (in MB), counted in 64 MB pieces. The pieces are
// only reserved (no access), so this costs no memory, and they are all given back at the end.
int freeAddressSpaceMB(void) {
    const size_t piece = 64ull << 20;
    static void *pieces[2048];
    int count = 0;
    while (count < 2048) {
        void *map = mmap(0, piece, PROT_NONE, MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
        if (map == MAP_FAILED) break;
        pieces[count++] = map;
    }
    for (int i = 0; i < count; i++) {
        munmap(pieces[i], piece);
    }
    return count * 64;
}

void init_loadDefaultEnv() {
    /* Define default env */

    // Silent Caciocavallo NPE error in locating Android-only lib
    setenv("LD_LIBRARY_PATH", "", 1);

    // Ignore mipmap for performance(?) seems does not affect iOS
    //setenv("LIBGL_MIPMAP", "3", 1);

    // Disable overloaded functions hack for Minecraft 1.17+
    setenv("LIBGL_NOINTOVLHACK", "1", 1);

    // Fix white color on banner and sheep, since GL4ES 1.1.5
    setenv("LIBGL_NORMALIZE", "1", 1);

    // Override OpenGL version to 4.1 for Zink
    setenv("MESA_GL_VERSION_OVERRIDE", "4.1", 1);

    // Runs JVM in a separate thread
    setenv("HACK_IGNORE_START_ON_FIRST_THREAD", "1", 1);
}

void init_loadCustomEnv() {
    // Sodium stops the game when it sees this variable (its PojavLauncher check, which the
    // "Podium" mod used to switch off). Crystall never needs it, so make sure it is not set.
    unsetenv("POJAV_RENDERER");
    NSString *envvars = getPrefObject(@"java.env_variables");
    if (envvars == nil) return;
    NSLog(@"[JavaLauncher] Reading custom environment variables");
    for (NSString *line in [envvars componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceCharacterSet]) {
        if (![line containsString:@"="]) {
            NSLog(@"[JavaLauncher] Warning: skipped empty value custom env variable: %@", line);
            continue;
        }
        NSRange range = [line rangeOfString:@"="];
        NSString *key = [line substringToIndex:range.location];
        NSString *value = [line substringFromIndex:range.location+range.length];
        if ([key isEqualToString:@"POJAV_RENDERER"]) {
            NSLog(@"[JavaLauncher] Skipped custom env variable %@: Sodium refuses to run with it", key);
            continue;
        }
        setenv(key.UTF8String, value.UTF8String, 1);
        NSLog(@"[JavaLauncher] Added custom env variable: %@", line);
    }
}

void init_loadCustomJvmFlags(int* argc, const char** argv) {
    NSString *jvmargs = [PLProfiles resolveKeyForCurrentProfile:@"javaArgs"];
    if (jvmargs == nil) return;
    // Make the separator happy
    jvmargs = [jvmargs stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
    jvmargs = [@" " stringByAppendingString:jvmargs];

    NSLog(@"[JavaLauncher] Reading custom JVM flags");
    NSArray *argsToPurge = @[@"Xms", @"Xmx", @"d32", @"d64"];
    for (NSString *arg in [jvmargs componentsSeparatedByString:@" -"]) {
        NSString *jvmarg = [arg stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if (jvmarg.length == 0) continue;
        BOOL ignore = NO;
        for (NSString *argToPurge in argsToPurge) {
            if ([jvmarg hasPrefix:argToPurge]) {
                NSLog(@"[JavaLauncher] Ignored JVM flag: -%@", jvmarg);
                ignore = YES;
                break;
            }
        }
        if (ignore) continue;

        ++*argc;
        argv[*argc] = [@"-" stringByAppendingString:jvmarg].UTF8String;

        NSLog(@"[JavaLauncher] Added custom JVM flag: %s", argv[*argc]);
    }
}

// Minecraft 1.21.6 rewrote cloud rendering to read a buffer texture in its core shaders
// (checked: 1.21.1 does not, 1.21.8 and newer do). Use the vanilla release date to detect it,
// since modded versions (Fabric etc.) carry the loader's date instead.
static BOOL versionUsesBufferTextures(id launchTarget) {
    if (![launchTarget isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *metadata = launchTarget;
    NSString *vanillaId = metadata[@"inheritsFrom"] ?: metadata[@"id"];
    NSString *releaseTime = nil;
    if (vanillaId.length > 0) {
        NSString *path = [NSString stringWithFormat:@"%1$s/versions/%2$@/%2$@.json", getenv("GAME_DIR"), vanillaId];
        NSDictionary *vanilla = parseJSONFromFile(path);
        if ([vanilla isKindOfClass:NSDictionary.class] && !vanilla[@"NSErrorObject"]) {
            releaseTime = vanilla[@"releaseTime"];
        }
    }
    if (!releaseTime && !metadata[@"inheritsFrom"]) {
        releaseTime = metadata[@"releaseTime"];
    }
    if (![releaseTime isKindOfClass:NSString.class] || releaseTime.length < 10) return NO;
    // After 1.21.5 (2025-03-25); "YYYY-MM-DD" compares correctly as a string
    return [[releaseTime substringToIndex:10] compare:@"2025-03-26"] != NSOrderedAscending;
}

static BOOL librariesContain(NSDictionary *metadata, NSString *prefix) {
    if (![metadata isKindOfClass:NSDictionary.class] || ![metadata[@"libraries"] isKindOfClass:NSArray.class]) return NO;
    for (NSDictionary *library in metadata[@"libraries"]) {
        if ([library isKindOfClass:NSDictionary.class] && [library[@"name"] isKindOfClass:NSString.class] &&
            [library[@"name"] hasPrefix:prefix]) {
            return YES;
        }
    }
    return NO;
}

// Minecraft 26.3 compiles its shaders to SPIR-V and turns them back into GLSL 330 with
// SPIRV-Cross for OpenGL (it needs lwjgl-spvc; 26.2 and older do not). Every one of those
// shaders declares uniform blocks.
static BOOL versionRecompilesShadersWithSPIRVCross(id launchTarget) {
    if (![launchTarget isKindOfClass:NSDictionary.class]) return NO;
    NSDictionary *metadata = launchTarget;
    NSString *prefix = @"org.lwjgl:lwjgl-spvc:";
    if (librariesContain(metadata, prefix)) return YES;
    NSString *vanillaId = metadata[@"inheritsFrom"];
    if (vanillaId.length == 0) return NO;
    NSString *path = [NSString stringWithFormat:@"%1$s/versions/%2$@/%2$@.json", getenv("GAME_DIR"), vanillaId];
    NSDictionary *vanilla = parseJSONFromFile(path);
    return [vanilla isKindOfClass:NSDictionary.class] && !vanilla[@"NSErrorObject"] && librariesContain(vanilla, prefix);
}

NSString *rendererForLaunch(id launchTarget) {
    NSString *renderer = [PLProfiles resolveKeyForCurrentProfile:@"renderer"];
    BOOL isAngle = [renderer isEqualToString:@ RENDERER_NAME_MTL_ANGLE];
    BOOL isAuto = [renderer isEqualToString:@"auto"];
    if ((isAngle || isAuto) && versionUsesBufferTextures(launchTarget)) {
        // Minecraft 1.21.6+ draws clouds with a buffer texture (isamplerBuffer + texelFetch).
        // ANGLE's Metal backend fails to compile that ("undeclared identifier ANGLE_texelFetch")
        // and the game crashes on start. MobileGlues emulates buffer textures, so use it instead.
        // "auto" is resolved here as well: Minecraft 26.3+ (SDL3) loads the GL library before
        // it sends any context hint, so the later GLFW-hint based switch would come too late.
        return @ RENDERER_NAME_MOBILEGLUES;
    }
    if ([renderer hasPrefix:@"libOSMesa"] && versionRecompilesShadersWithSPIRVCross(launchTarget)) {
        // The bundled Mesa 21 Zink runs on MoltenVK, which has no transform feedback, so Mesa
        // reports 0 transform feedback buffers and then rejects every uniform block with
        // "invalid xfb_buffer specified 0 is larger than MAX_TRANSFORM_FEEDBACK_BUFFERS - 1 (-1)".
        // Minecraft 26.3 cannot load a single shader that way, so use MobileGlues instead.
        return @ RENDERER_NAME_MOBILEGLUES;
    }
    return renderer;
}

// Whether the instance about to start has mods. Mods may load their own native libraries
// (imgui, FFmpeg for videos, ...), and on devices with TXM those only load while StikDebug stays attached.
static BOOL instanceHasMods(id launchTarget) {
    if (![launchTarget isKindOfClass:NSDictionary.class]) return NO;
    NSString *gameDir = [NSString stringWithFormat:@"%s/instances/%@/%@",
        getenv("AME_HOME"), getPrefObject(@"general.game_directory"),
        [PLProfiles resolveKeyForCurrentProfile:@"gameDir"]].stringByStandardizingPath;
    NSArray *files = [NSFileManager.defaultManager contentsOfDirectoryAtPath:[gameDir stringByAppendingPathComponent:@"mods"] error:nil];
    for (NSString *file in files) {
        if ([file.pathExtension.lowercaseString isEqualToString:@"jar"]) return YES;
    }
    return NO;
}

// Crystall ships an iOS build of JNA's native library, version 5.13.0 (see tweakVersionJson). Newer
// Minecraft versions (26.x) need a newer JNA, whose jar unpacks its macOS library at run time: that
// unsigned library only loads while the dyld bypass is active, mods or not.
static BOOL versionNeedsNewerJNA(id launchTarget) {
    if (![launchTarget isKindOfClass:NSDictionary.class]) return NO;
    NSArray *libraries = launchTarget[@"libraries"];
    if (![libraries isKindOfClass:NSArray.class]) return NO;
    for (NSDictionary *library in libraries) {
        if (![library isKindOfClass:NSDictionary.class]) continue;
        NSString *name = library[@"name"];
        if (![name isKindOfClass:NSString.class] || ![name hasPrefix:@"net.java.dev.jna:jna:"]) continue;
        NSArray<NSString *> *parts = [[name componentsSeparatedByString:@":"][2] componentsSeparatedByString:@"."];
        int major = parts.count > 0 ? parts[0].intValue : 0;
        int minor = parts.count > 1 ? parts[1].intValue : 0;
        int patch = parts.count > 2 ? parts[2].intValue : 0;
        if (major > 5 || (major == 5 && (minor > 13 || (minor == 13 && patch > 0)))) {
            return YES;
        }
    }
    return NO;
}

// MCEF Modern runs Chromium, which cannot work on iOS. Crystall ships a stand-in with the same mod id
// and API that draws pages with iOS web views (mods/crystall-mcef). On Fabric 1.21.11, real MCEF jars
// are moved to mods/crystall-disabled/ and the stand-in takes their place.
static void replaceMCEFForIOS(NSString *gameDir, NSDictionary *launchTarget) {
    static NSString *const standInName = @"mcef-modern-crystall-ios.jar";
    NSString *modsDir = [gameDir stringByAppendingPathComponent:@"mods"];
    NSString *installed = [modsDir stringByAppendingPathComponent:standInName];
    NSString *version = launchTarget[@"inheritsFrom"] ?: launchTarget[@"id"];
    NSString *mainClass = launchTarget[@"mainClass"];
    BOOL fabric121_11 = [version isKindOfClass:NSString.class] && [version isEqualToString:@"1.21.11"]
        && [mainClass isKindOfClass:NSString.class] && [mainClass containsString:@"fabricmc"];
    if (!fabric121_11) {
        // The stand-in only works on Fabric 1.21.11 and would stop other versions from starting
        if ([fm fileExistsAtPath:installed]) {
            NSLog(@"[JavaLauncher] Removing the MCEF stand-in: this launch is not Fabric 1.21.11");
            [fm removeItemAtPath:installed error:nil];
        }
        return;
    }

    BOOL usesMCEF = [fm fileExistsAtPath:installed];
    NSString *disabledDir = [modsDir stringByAppendingPathComponent:@"crystall-disabled"];
    for (NSString *file in [fm contentsOfDirectoryAtPath:modsDir error:nil]) {
        NSString *lower = file.lowercaseString;
        if (![lower containsString:@"mcef"] || ![lower hasSuffix:@".jar"] || [file isEqualToString:standInName]) continue;
        usesMCEF = YES;
        [fm createDirectoryAtPath:disabledDir withIntermediateDirectories:YES attributes:nil error:nil];
        NSString *target = [disabledDir stringByAppendingPathComponent:file];
        [fm removeItemAtPath:target error:nil];
        NSError *error;
        if ([fm moveItemAtPath:[modsDir stringByAppendingPathComponent:file] toPath:target error:&error]) {
            NSLog(@"[JavaLauncher] Moved %@ to mods/crystall-disabled: Chromium cannot run on iOS, Crystall's stand-in is used instead", file);
        } else {
            NSLog(@"[JavaLauncher] Could not move %@ away: %@", file, error.localizedDescription);
        }
    }
    if (!usesMCEF) return;

    NSString *bundled = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:[@"mcef" stringByAppendingPathComponent:standInName]];
    if (![fm fileExistsAtPath:bundled] || [fm contentsEqualAtPath:bundled andPath:installed]) return;
    [fm removeItemAtPath:installed error:nil];
    NSError *error;
    if ([fm copyItemAtPath:bundled toPath:installed error:&error]) {
        NSLog(@"[JavaLauncher] Installed Crystall's MCEF stand-in (web pages through iOS web views)");
    } else {
        NSLog(@"[JavaLauncher] Could not install the MCEF stand-in: %@", error.localizedDescription);
    }
}

int launchJVM(NSString *username, id launchTarget, int width, int height, int minVersion) {
    NSLog(@"[JavaLauncher] Beginning JVM launch");

    init_loadDefaultEnv();
    init_loadCustomEnv();

    DeviceGetJITFlags(YES); // refresh JIT flags right after loading env
    BOOL requiresTXMWorkaround = DeviceHasJITFlags(JIT_FLAG_FORCE_MIRRORED | JIT_FLAG_HAS_TXM);
    BOOL jit26AlwaysAttached = getPrefBool(@"debug.debug_always_attached_jit");
    if (requiresTXMWorkaround && !jit26AlwaysAttached && instanceHasMods(launchTarget)) {
        NSLog(@"[JavaLauncher] This instance has mods: staying attached to StikDebug so that their native libraries can load.");
        jit26AlwaysAttached = YES;
    }
    if (requiresTXMWorkaround && !jit26AlwaysAttached && versionNeedsNewerJNA(launchTarget)) {
        NSLog(@"[JavaLauncher] This Minecraft version needs a newer JNA than Crystall's iOS build: staying attached to StikDebug so that its native library can load.");
        jit26AlwaysAttached = YES;
    }
    if (requiresTXMWorkaround) {
        static void *result;
        if(!result) result = JIT26CreateRegionLegacy(getpagesize());
        if ((uint32_t)result != 0x690000E0) {
            munmap(result, getpagesize());
            // we can't continue since legacy script only allows calling breakpoint once
            NSString *inBundleScriptPath = [NSBundle.mainBundle pathForResource:@"UniversalJIT26" ofType:@"js"];
            NSString *lcAppInfoPath = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"LCAppInfo.plist"];
            NSMutableDictionary *lcAppInfo = [NSMutableDictionary dictionaryWithContentsOfFile:lcAppInfoPath];
            if(lcAppInfo) {
                // if this is inside LiveContainer, we assign script ourselves and prompt user to restart Crystall
                lcAppInfo[@"jitLaunchScriptJs"] = [[NSData dataWithContentsOfFile:inBundleScriptPath] base64EncodedStringWithOptions:0];
                if([lcAppInfo writeToFile:lcAppInfoPath atomically:YES]) {
                    showDialog(localize(@"Error", nil), @"Crystall was launched with a legacy script. We have updated the script to Universal, please restart LiveContainer to continue.");
                    [PLLogOutputView handleExitCode:1];
                    return 1;
                }
            }
            [NSFileManager.defaultManager copyItemAtPath:inBundleScriptPath toPath:[NSString stringWithFormat:@"%s/UniversalJIT26.js", getenv("AME_HOME")] error:nil];
            showDialog(localize(@"Error", nil), @"Support for legacy script has been removed. Please switch to Universal JIT script. To import it, long-press on Crystall when enabling JIT in StikDebug and tap \"Assign Script\", then go to Crystall's Documents directory and pick it.");
            [PLLogOutputView handleExitCode:1];
            return 1;
        }
        JIT26SendJITScript([NSString stringWithContentsOfFile:[NSBundle.mainBundle pathForResource:@"UniversalJIT26Extension" ofType:@"js"]]);
        JIT26SetDetachAfterFirstBr(!jit26AlwaysAttached);
        // make sure we don't get stuck in EXC_BAD_ACCESS
        task_set_exception_ports(mach_task_self(), EXC_MASK_BAD_ACCESS, 0, EXCEPTION_DEFAULT, MACHINE_THREAD_STATE);
    }
    if (!requiresTXMWorkaround || jit26AlwaysAttached) {
        if (jit26AlwaysAttached) {
            // Only allow StikDebug to catch our breakpoints to prevent any stutters
            task_set_exception_ports(mach_task_self(), EXC_MASK_ALL & ~EXC_MASK_BREAKPOINT, 0,
                EXCEPTION_DEFAULT, THREAD_STATE_NONE);
        }
        // Activate Library Validation bypass for external runtime and dylibs (JNA, etc)
        init_bypassDyldLibValidation();
    } else {
        NSLog(@"[DyldLVBypass] Hook disabled! Loading unsigned dylib will cause code signature error. Turn on \"Keep attached to StikDebug\" in the debug settings if a mod needs one.");
    }

    BOOL launchJar = NO;
    NSString *gameDir;
    NSString *defaultJRETag;
    NSCAssert(launchTarget, @"Unexpected nil launchTarget");
    if ([launchTarget isKindOfClass:NSDictionary.class]) {
        // Get preferred Java version from current profile
        int preferredJavaVersion = [PLProfiles resolveKeyForCurrentProfile:@"javaVersion"].intValue;
        if (preferredJavaVersion > 0) {
            if (minVersion > preferredJavaVersion) {
                NSLog(@"[JavaLauncher] Profile's preferred Java version (%d) does not meet the minimum version (%d), dropping request", preferredJavaVersion, minVersion);
            } else {
                NSDebugLog(@"[PLProfiles] Applying javaVersion");
                minVersion = preferredJavaVersion;
            }
        }
        if (minVersion <= 8) {
            defaultJRETag = @"1_16_5_older";
        } else {
            defaultJRETag = @"1_17_newer";
        }

        // Setup RENDERER
        NSString *profileRenderer = [PLProfiles resolveKeyForCurrentProfile:@"renderer"];
        NSString *renderer = rendererForLaunch(launchTarget);
        if (profileRenderer && ![renderer isEqualToString:profileRenderer]) {
            NSLog(@"[JavaLauncher] %@ cannot run the shaders of this version, using MobileGlues", profileRenderer);
        }
        NSLog(@"[JavaLauncher] RENDERER is set to %@\n", renderer);
        setenv("RENDERER", renderer.UTF8String, 1);
        // Setup gameDir
        gameDir = [NSString stringWithFormat:@"%s/instances/%@/%@",
            getenv("AME_HOME"), getPrefObject(@"general.game_directory"),
            [PLProfiles resolveKeyForCurrentProfile:@"gameDir"]]
            .stringByStandardizingPath;
        replaceMCEFForIOS(gameDir, launchTarget);
    } else {
        defaultJRETag = @"execute_jar";
        gameDir = @(getenv("GAME_DIR"));
        launchJar = YES;
    }
    NSLog(@"[JavaLauncher] Looking for Java %d or later", minVersion);
    NSString *javaHome = getSelectedJavaHome(defaultJRETag, minVersion);

    if (javaHome == nil) {
        UIKit_returnToSplitView();
        BOOL isExecuteJar = [defaultJRETag isEqualToString:@"execute_jar"];
        showDialog(localize(@"Error", nil), [NSString stringWithFormat:localize(@"java.error.missing_runtime", nil),
            isExecuteJar ? [launchTarget lastPathComponent] : PLProfiles.current.selectedProfile[@"lastVersionId"], minVersion]);
        return 1;
    } else if ([javaHome hasPrefix:@(getenv("AME_HOME"))]) {
        // Copy libawt_xawt.dylib
        NSString *dest = [NSString stringWithFormat:@"%@/lib/libawt_xawt.dylib", javaHome];
        NSString *source = [NSString stringWithFormat:@"%@/Frameworks/libawt_xawt.dylib", NSBundle.mainBundle.bundlePath];
        NSError *error;
        [fm removeItemAtPath:dest error:nil];
        [fm copyItemAtPath:source toPath:dest error:&error];
        if (error) {
            NSLog(@"[JavaLauncher] Copy libawt_xawt.dylib failed: %@", error.localizedDescription);
        }
    }

    setenv("JAVA_HOME", javaHome.UTF8String, 1);
    NSLog(@"[JavaLauncher] JAVA_HOME has been set to %@", javaHome);

    int allocmem;
    if (getPrefBool(@"java.auto_ram")) {
        CGFloat autoRatio = getEntitlementValue(@"com.apple.private.memorystatus") ? 0.4 : 0.25;
        allocmem = roundf((NSProcessInfo.processInfo.physicalMemory >> 20) * autoRatio);
    } else {
        allocmem = getPrefInt(@"java.allocated_memory");
    }
    NSLog(@"[JavaLauncher] Max RAM allocation is set to %d MB", allocmem);
    // iPadOS closes an app that goes over its memory limit, without any error. Besides the Java heap,
    // the game needs memory for the renderer, textures and Java itself: keep about 1 GB free for
    // that, so a memory setting that is too high does not end the game in the middle of playing.
    size_t availableBytes = os_proc_available_memory();
    if (availableBytes > 0) {
        int availableMB = (int)(availableBytes >> 20);
        int heapLimit = availableMB - 1024;
        NSLog(@"[JavaLauncher] iPadOS allows Crystall %d MB more memory", availableMB);
        if (allocmem > heapLimit) {
            int lowered = MAX(heapLimit, MIN(allocmem, 1024));
            if (lowered < allocmem) {
                NSLog(@"[JavaLauncher] Lowered the RAM allocation from %d MB to %d MB, so that iPadOS does not close the game for using too much memory", allocmem, lowered);
                allocmem = lowered;
            }
        }
    }
    // Without the extended virtual addressing entitlement, iPadOS gives the app a small address
    // space, and Java reserves the whole heap in it up front. Native code (the renderer, SDL, the
    // shader compilers of Minecraft 26.x, textures) then finds no room left and the game ends at once
    // with std::bad_alloc. Leave 2.5 GB of address space for it.
    if (!getEntitlementValue(@"com.apple.developer.kernel.extended-virtual-addressing")) {
        int freeMB = freeAddressSpaceMB();
        int nativeMB = 2560;
        NSLog(@"[JavaLauncher] Free address space: %d MB (no extended virtual addressing)", freeMB);
        if (freeMB > 0 && allocmem > freeMB - nativeMB) {
            int lowered = MAX(1024, freeMB - nativeMB);
            if (lowered < allocmem) {
                NSLog(@"[JavaLauncher] Lowered the RAM allocation from %d MB to %d MB, to leave room for the renderer and native libraries", allocmem, lowered);
                allocmem = lowered;
            }
        }
    }
    if (!validateVirtualMemorySpace(allocmem)) {
        UIKit_returnToSplitView();
        if (getEntitlementValue(@"com.apple.developer.kernel.increased-memory-limit")) {
            showDialog(localize(@"Error", nil), @"Insufficient contiguous virtual memory space. Lower memory allocation and try again.");
        } else {
            showDialog(localize(@"Error", nil), @"Insufficient contiguous virtual memory space. Increased Memory Limit entitlement is missing, please add it via GetMoreRam app.");
        }
        return 1;
    }

    // Setup options.txt
    [MinecraftOptionUtils setupOptionsAtGameDir:gameDir];
    
    int margc = -1;
    const char *margv[1000];

    margv[++margc] = [NSString stringWithFormat:@"%@/bin/java", javaHome].UTF8String;
    margv[++margc] = "-XstartOnFirstThread";
    if (!launchJar) {
        margv[++margc] = "-Djava.system.class.loader=net.kdt.pojavlaunch.PojavClassLoader";
    }
    // Start with a quarter of the heap (128 to 512 MB): with 128 MB, Java spent the first seconds of
    // the game start collecting garbage and growing the heap step by step
    int initialHeap = MAX(128, MIN(512, allocmem / 4));
    margv[++margc] = [NSString stringWithFormat:@"-Xms%dM", initialHeap].UTF8String;
    margv[++margc] = [NSString stringWithFormat:@"-Xmx%dM", allocmem].UTF8String;
    // Petey Client draws PC style ImGui panels whenever ImGui loads, and its touch friendly menu only
    // where ImGui fails (as on Amethyst). Crystall ships a working ImGui, so ask for the plain menu.
    margv[++margc] = "-Dpetey.plainmenu=true";
    margv[++margc] = [NSString stringWithFormat:@"-Djava.library.path=%@/Frameworks", NSBundle.mainBundle.bundlePath].UTF8String;
    // Mods with imgui-java (Anubis, ...) would unpack their unsigned macOS library, which only loads
    // while StikDebug stays attached: point them at Crystall's signed iOS build instead
    NSString *imguiLibrary = [NSBundle.mainBundle.bundlePath stringByAppendingPathComponent:@"Frameworks/libimgui-java64.dylib"];
    if ([NSFileManager.defaultManager fileExistsAtPath:imguiLibrary]) {
        margv[++margc] = [NSString stringWithFormat:@"-Dimgui.library.path=%@/Frameworks", NSBundle.mainBundle.bundlePath].UTF8String;
    }
    margv[++margc] = [NSString stringWithFormat:@"-Duser.dir=%@", gameDir].UTF8String;
    margv[++margc] = [NSString stringWithFormat:@"-Duser.home=%s", getenv("AME_HOME")].UTF8String;
    margv[++margc] = [NSString stringWithFormat:@"-Duser.timezone=%@", NSTimeZone.localTimeZone.name].UTF8String;
    margv[++margc] = [NSString stringWithFormat:@"-DUIScreen.maximumFramesPerSecond=%d", (int)UIScreen.mainScreen.maximumFramesPerSecond].UTF8String;
    margv[++margc] = "-Dorg.lwjgl.glfw.checkThread0=false";
    margv[++margc] = "-Dorg.lwjgl.system.allocator=system";
    //margv[++margc] = "-Dorg.lwjgl.util.NoChecks=true";
    margv[++margc] = "-Dlog4j2.formatMsgNoLookups=true";
    // Sodium checks that LWJGL is exactly the version it was built against and stops the game
    // otherwise. Crystall runs its own LWJGL 3.3.3 build for iOS, so switch that check off;
    // together with the POJAV_RENDERER cleanup above, Sodium no longer needs the Podium mod.
    margv[++margc] = "-Dsodium.checks.issue2561=false";
    // The iOS JDK has no Java Sound device. Crystall brings one (crystall_audio.m);
    // make it the default so mods that play music through Java Sound get sound.
    margv[++margc] = "-Djavax.sound.sampled.SourceDataLine=org.crystall.sound.CrystallMixerProvider";

    // Preset OpenGL libname
    const char *glLibName = getenv("RENDERER");
    if (glLibName) {
        if (!strcmp(glLibName, "auto")) {
            // workaround only applies to 1.20.2+
            glLibName = RENDERER_NAME_MTL_ANGLE;
        }
        margv[++margc] = [NSString stringWithFormat:@"-Dorg.lwjgl.opengl.libname=%s", glLibName].UTF8String;
    }

    NSString *librariesPath = [NSString stringWithFormat:@"%@/libs", NSBundle.mainBundle.bundlePath];
    margv[++margc] = [NSString stringWithFormat:@"-javaagent:%@/patchjna_agent.jar=", librariesPath].UTF8String;
    if(getPrefBool(@"general.cosmetica")) {
        margv[++margc] = [NSString stringWithFormat:@"-javaagent:%@/arc_dns_injector.jar=23.95.137.176", librariesPath].UTF8String;
    }

    // Workaround random stack guard allocation crashes
    margv[++margc] = "-XX:+UnlockExperimentalVMOptions";
    margv[++margc] = "-XX:+DisablePrimordialThreadGuardPages";

    // On iOS 26, use mirror mapped JIT by default
    if (@available(iOS 26.0, *)) {
        margv[++margc] = "-XX:+MirrorMappedCodeCache";
    }

    // Garbage collector settings of Mojang's own launcher: G1 with short pauses and large
    // regions, so the game stutters less while it allocates (big texture and chunk arrays
    // stay out of G1's slow "humongous" path). Skipped when the profile's custom JVM flags
    // pick a collector themselves, since a second collector would stop the JVM from starting.
    NSString *customJvmArgs = [PLProfiles resolveKeyForCurrentProfile:@"javaArgs"];
    if (![customJvmArgs isKindOfClass:NSString.class] ||
        [customJvmArgs rangeOfString:@"-XX:\\+Use[A-Za-z0-9]*GC\\b" options:NSRegularExpressionSearch].location == NSNotFound) {
        margv[++margc] = "-XX:+UseG1GC";
        margv[++margc] = "-XX:G1NewSizePercent=20";
        margv[++margc] = "-XX:G1ReservePercent=20";
        margv[++margc] = "-XX:MaxGCPauseMillis=50";
        margv[++margc] = "-XX:G1HeapRegionSize=32M";
    }
    // No hsperfdata file: only tools like jstat read it, which do not exist on iOS, and
    // the JVM would otherwise keep a file-backed mapping in tmp that it writes to all the time.
    margv[++margc] = "-XX:-UsePerfData";

    // Disable Forge 1.16.x early progress window
    margv[++margc] = "-Dfml.earlyprogresswindow=false";

    // Load java
    NSString *libjlipath8 = [NSString stringWithFormat:@"%@/lib/jli/libjli.dylib", javaHome]; // java 8
    NSString *libjlipath11 = [NSString stringWithFormat:@"%@/lib/libjli.dylib", javaHome]; // java 11+
    BOOL isJava8 = [fm fileExistsAtPath:libjlipath8];
    setenv("INTERNAL_JLI_PATH", (isJava8 ? libjlipath8 : libjlipath11).UTF8String, 1);
    void* libjli = dlopen(getenv("INTERNAL_JLI_PATH"), RTLD_GLOBAL);

    if (!libjli) {
        const char *error = dlerror();
        NSLog(@"[Init] JLI lib = NULL: %s", error);
        UIKit_returnToSplitView();
        showDialog(localize(@"Error", nil), @(error));
        return 1;
    }

    // Setup Caciocavallo
    margv[++margc] = "-Djava.awt.headless=false";
    margv[++margc] = "-Dcacio.font.fontmanager=sun.awt.X11FontManager";
    margv[++margc] = "-Dcacio.font.fontscaler=sun.font.FreetypeFontScaler";
    margv[++margc] = [NSString stringWithFormat:@"-Dcacio.managed.screensize=%dx%d", width, height].UTF8String;
    margv[++margc] = "-Dswing.defaultlaf=javax.swing.plaf.metal.MetalLookAndFeel";
    if (isJava8) {
        // Setup Caciocavallo
        margv[++margc] = "-Dawt.toolkit=net.java.openjdk.cacio.ctc.CTCToolkit";
        margv[++margc] = "-Djava.awt.graphicsenv=net.java.openjdk.cacio.ctc.CTCGraphicsEnvironment";
    } else {
        // Required by Cosmetica to inject DNS
        margv[++margc] = "--add-opens=java.base/java.net=ALL-UNNAMED";

        // Setup Caciocavallo
        margv[++margc] = "-Dawt.toolkit=com.github.caciocavallosilano.cacio.ctc.CTCToolkit";
        margv[++margc] = "-Djava.awt.graphicsenv=com.github.caciocavallosilano.cacio.ctc.CTCGraphicsEnvironment";

        // Required by Caciocavallo17 to access internal API
        margv[++margc] = "--add-exports=java.desktop/java.awt=ALL-UNNAMED";
        margv[++margc] = "--add-exports=java.desktop/java.awt.peer=ALL-UNNAMED";
        margv[++margc] = "--add-exports=java.desktop/sun.awt.image=ALL-UNNAMED";
        margv[++margc] = "--add-exports=java.desktop/sun.java2d=ALL-UNNAMED";
        margv[++margc] = "--add-exports=java.desktop/java.awt.dnd.peer=ALL-UNNAMED";
        margv[++margc] = "--add-exports=java.desktop/sun.awt=ALL-UNNAMED";
        margv[++margc] = "--add-exports=java.desktop/sun.awt.event=ALL-UNNAMED";
        margv[++margc] = "--add-exports=java.desktop/sun.awt.datatransfer=ALL-UNNAMED";
        margv[++margc] = "--add-exports=java.desktop/sun.font=ALL-UNNAMED";
        margv[++margc] = "--add-exports=java.base/sun.security.action=ALL-UNNAMED";
        margv[++margc] = "--add-opens=java.base/java.util=ALL-UNNAMED";
        margv[++margc] = "--add-opens=java.desktop/java.awt=ALL-UNNAMED";
        margv[++margc] = "--add-opens=java.desktop/sun.font=ALL-UNNAMED";
        margv[++margc] = "--add-opens=java.desktop/sun.java2d=ALL-UNNAMED";
        margv[++margc] = "--add-opens=java.base/java.lang.reflect=ALL-UNNAMED";

        // TODO: workaround, will be removed once the startup part works without PLaunchApp
        margv[++margc] = "--add-exports=cpw.mods.bootstraplauncher/cpw.mods.bootstraplauncher=ALL-UNNAMED";
    }

    // Add Caciocavallo bootclasspath
    NSString *cacio_classpath = [NSString stringWithFormat:@"-Xbootclasspath/%s", isJava8 ? "p" : "a"];
    NSString *cacio_libs_path = [NSString stringWithFormat:@"%@/libs_caciocavallo%s", NSBundle.mainBundle.bundlePath, isJava8 ? "" : "17"];
    NSArray *files = [fm contentsOfDirectoryAtPath:cacio_libs_path error:nil];
    for(NSString *file in files) {
        if ([file hasSuffix:@".jar"]) {
            cacio_classpath = [NSString stringWithFormat:@"%@:%@/%@", cacio_classpath, cacio_libs_path, file];
        }
    }
    margv[++margc] = cacio_classpath.UTF8String;

    // FIXME: the JVM arg is deprecated; and it is currently broken for Java 25
    if (!getenv("JVM_KEEP_UseCompressedClassPointers") || !getEntitlementValue(@"com.apple.developer.kernel.extended-virtual-addressing")) {
        // In jailed environment, where extended virtual addressing entitlement isn't
        // present (for free dev account), allocating compressed space fails.
        // FIXME: does extended VA allow allocating compressed class space?
        margv[++margc] = "-XX:-UseCompressedClassPointers";
    }

    if ([launchTarget isKindOfClass:NSDictionary.class]) {
        for (NSString *arg in launchTarget[@"arguments"][@"jvm_processed"]) {
            margv[++margc] = arg.UTF8String;
        }
    }

    init_loadCustomJvmFlags(&margc, (const char **)margv);
    NSLog(@"[Init] Found JLI lib");

    NSString *classpath = [NSString stringWithFormat:@"%@/*", librariesPath];
    if (launchJar) {
        classpath = [classpath stringByAppendingFormat:@":%@", launchTarget];
    }
    margv[++margc] = "-cp";
    margv[++margc] = classpath.UTF8String;
    margv[++margc] = "net.kdt.pojavlaunch.PojavLauncher";

    if (launchJar) {
        margv[++margc] = "-jar";
    } else {
        margv[++margc] = username.UTF8String;
    }

    if ([launchTarget isKindOfClass:NSDictionary.class]) {
        margv[++margc] = [launchTarget[@"id"] UTF8String];
    } else {
        margv[++margc] = [launchTarget UTF8String];
    }
    //margv[++margc] = "ghidra.GhidraRun";

    pJLI_Launch = (JLI_Launch_func *)dlsym(libjli, "JLI_Launch");

    if (NULL == pJLI_Launch) {
        NSLog(@"[Init] JLI_Launch = NULL");
        return -2;
    }

    NSLog(@"[Init] Calling JLI_Launch");

    // Cr4shed known issue: exit after crash dump,
    // reset signal handler so that JVM can catch them
    signal(SIGSEGV, SIG_DFL);
    signal(SIGPIPE, SIG_DFL);
    signal(SIGBUS, SIG_DFL);
    signal(SIGILL, SIG_DFL);
    signal(SIGFPE, SIG_DFL);
    signal(SIGABRT, logAbort);

    // Free split VC
    tmpRootVC = nil;

    return pJLI_Launch(++margc, margv,
                   0, NULL, // sizeof(const_jargs) / sizeof(char *), const_jargs,
                   0, NULL, // sizeof(const_appclasspath) / sizeof(char *), const_appclasspath,
                   // These values are ignored in Java 17, so keep it anyways
                   "1.8.0-internal",
                   "1.8",

                   "java", "openjdk",
                   /* (const_jargs != NULL) ? JNI_TRUE : */ JNI_FALSE,
                   JNI_TRUE, JNI_FALSE, JNI_TRUE);
}
