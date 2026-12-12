package org.lwjgl.util.shaderc;

import java.nio.ByteBuffer;
import java.nio.IntBuffer;

import javax.annotation.Nullable;

import org.lwjgl.PointerBuffer;
import org.lwjgl.system.SharedLibrary;

/**
 * Crystall stand-in for LWJGL 3.4's SPIRV-Tools binding (Minecraft 26.4 checks its compiled shaders with it).
 *
 * <p>Crystall's iOS shaderc library comes without the SPIRV-Tools API, so nothing here calls native code:
 * the shaders come straight from Minecraft's own GLSL compiler (shaderc), and every check reports success.
 * Contexts and option objects are plain non-zero handles; there are never diagnostics to read or free.</p>
 */
public final class SPV {
    private SPV() {}

    public static final int
        SPV_SUCCESS = 0,
        SPV_UNSUPPORTED = 1,
        SPV_END_OF_STREAM = 2,
        SPV_WARNING = 3,
        SPV_FAILED_MATCH = 4,
        SPV_REQUESTED_TERMINATION = 5,
        SPV_ERROR_INTERNAL = -1,
        SPV_ERROR_OUT_OF_MEMORY = -2,
        SPV_ERROR_INVALID_POINTER = -3,
        SPV_ERROR_INVALID_BINARY = -4,
        SPV_ERROR_INVALID_TEXT = -5,
        SPV_ERROR_INVALID_TABLE = -6,
        SPV_ERROR_INVALID_VALUE = -7,
        SPV_ERROR_INVALID_DIAGNOSTIC = -8,
        SPV_ERROR_INVALID_LOOKUP = -9,
        SPV_ERROR_INVALID_ID = -10,
        SPV_ERROR_INVALID_CFG = -11,
        SPV_ERROR_INVALID_LAYOUT = -12,
        SPV_ERROR_INVALID_CAPABILITY = -13,
        SPV_ERROR_INVALID_DATA = -14,
        SPV_ERROR_MISSING_EXTENSION = -15,
        SPV_ERROR_WRONG_VERSION = -16;

    /** Any non-zero value: a context or options object that only exists on the Java side. */
    private static final long HANDLE = 1L;

    public static SharedLibrary getLibrary() {
        return Shaderc.getLibrary();
    }

    // ---- versions and environments ----

    public static String spvSoftwareVersionString() { return "SPIRV-Tools (Crystall stand-in)"; }
    public static String spvSoftwareVersionDetailsString() { return spvSoftwareVersionString(); }
    public static String spvTargetEnvDescription(int env) { return "SPIR-V environment " + env; }

    public static boolean spvParseTargetEnv(ByteBuffer s, IntBuffer env) { return false; }
    public static boolean spvParseTargetEnv(CharSequence s, IntBuffer env) { return false; }
    public static boolean spvParseVulkanEnv(int vulkanVer, int spirvVer, IntBuffer env) { return false; }

    public static String spvOpcodeString(int opcode) { return "Op" + opcode; }

    // ---- contexts ----

    public static long spvContextCreate(int env) { return HANDLE; }
    public static void spvContextDestroy(long context) {}

    // ---- validator options ----

    public static long spvValidatorOptionsCreate() { return HANDLE; }
    public static void spvValidatorOptionsDestroy(long options) {}
    public static void spvValidatorOptionsSetUniversalLimit(long options, int limitType, int limit) {}
    public static void spvValidatorOptionsSetRelaxStoreStruct(long options, boolean val) {}
    public static void spvValidatorOptionsSetRelaxLogicalPointer(long options, boolean val) {}
    public static void spvValidatorOptionsSetBeforeHlslLegalization(long options, boolean val) {}
    public static void spvValidatorOptionsSetRelaxBlockLayout(long options, boolean val) {}
    public static void spvValidatorOptionsSetUniformBufferStandardLayout(long options, boolean val) {}
    public static void spvValidatorOptionsSetScalarBlockLayout(long options, boolean val) {}
    public static void spvValidatorOptionsSetWorkgroupScalarBlockLayout(long options, boolean val) {}
    public static void spvValidatorOptionsSetSkipBlockLayout(long options, boolean val) {}
    public static void spvValidatorOptionsSetAllowLocalSizeId(long options, boolean val) {}
    public static void spvValidatorOptionsSetAllowOffsetTextureOperand(long options, boolean val) {}
    public static void spvValidatorOptionsSetAllowVulkan32BitBitwise(long options, boolean val) {}
    public static void spvValidatorOptionsSetFriendlyNames(long options, boolean val) {}

    // ---- optimizer, reducer and fuzzer options (accepted and ignored) ----

    public static long spvOptimizerOptionsCreate() { return HANDLE; }
    public static void spvOptimizerOptionsDestroy(long options) {}
    public static void spvOptimizerOptionsSetRunValidator(long options, boolean val) {}
    public static void spvOptimizerOptionsSetValidatorOptions(long options, long val) {}
    public static void spvOptimizerOptionsSetMaxIdBound(long options, int val) {}
    public static void spvOptimizerOptionsSetPreserveBindings(long options, boolean val) {}
    public static void spvOptimizerOptionsSetPreserveSpecConstants(long options, boolean val) {}

    public static long spvReducerOptionsCreate() { return HANDLE; }
    public static void spvReducerOptionsDestroy(long options) {}
    public static void spvReducerOptionsSetStepLimit(long options, int limit) {}
    public static void spvReducerOptionsSetFailOnValidationError(long options, boolean val) {}
    public static void spvReducerOptionsSetTargetFunction(long options, int function) {}

    public static long spvFuzzerOptionsCreate() { return HANDLE; }
    public static void spvFuzzerOptionsDestroy(long options) {}
    public static void spvFuzzerOptionsEnableReplayValidation(long options) {}
    public static void spvFuzzerOptionsSetRandomSeed(long options, int seed) {}
    public static void spvFuzzerOptionsSetReplayRange(long options, int range) {}
    public static void spvFuzzerOptionsSetShrinkerStepLimit(long options, int limit) {}
    public static void spvFuzzerOptionsEnableFuzzerPassValidation(long options) {}
    public static void spvFuzzerOptionsEnableAllPasses(long options) {}

    // ---- validation: always valid, never a diagnostic ----

    private static int valid(@Nullable PointerBuffer diagnostic) {
        if (diagnostic != null && diagnostic.remaining() > 0) diagnostic.put(diagnostic.position(), 0L);
        return SPV_SUCCESS;
    }

    public static int spvValidate(long context, SPVBinary binary, @Nullable PointerBuffer diagnostic) { return valid(diagnostic); }
    public static int spvValidateWithOptions(long context, long options, SPVBinary binary, @Nullable PointerBuffer diagnostic) { return valid(diagnostic); }
    public static int spvValidateBinary(long context, IntBuffer words, @Nullable PointerBuffer diagnostic) {
        org.lwjgl.util.spvc.Spvc.trace("SPIR-V check: " + words.remaining() + " words, first " + Integer.toHexString(words.remaining() > 0 ? words.get(words.position()) : 0));
        return valid(diagnostic);
    }

    // ---- text and binary conversion (not available) ----

    public static int spvTextToBinary(long context, ByteBuffer text, PointerBuffer binary, @Nullable PointerBuffer diagnostic) { return unsupported(binary, diagnostic); }
    public static int spvTextToBinary(long context, CharSequence text, PointerBuffer binary, @Nullable PointerBuffer diagnostic) { return unsupported(binary, diagnostic); }
    public static int spvTextToBinaryWithOptions(long context, ByteBuffer text, int options, PointerBuffer binary, @Nullable PointerBuffer diagnostic) { return unsupported(binary, diagnostic); }
    public static int spvTextToBinaryWithOptions(long context, CharSequence text, int options, PointerBuffer binary, @Nullable PointerBuffer diagnostic) { return unsupported(binary, diagnostic); }
    public static int spvBinaryToText(long context, IntBuffer binary, int options, PointerBuffer text, @Nullable PointerBuffer diagnostic) { return unsupported(text, diagnostic); }

    private static int unsupported(@Nullable PointerBuffer result, @Nullable PointerBuffer diagnostic) {
        if (result != null && result.remaining() > 0) result.put(result.position(), 0L);
        valid(diagnostic);
        return SPV_UNSUPPORTED;
    }

    public static void spvTextDestroy(@Nullable SPVText text) {}
    public static void spvBinaryDestroy(@Nullable SPVBinary binary) {}

    // ---- diagnostics (none are ever made) ----

    @Nullable public static SPVDiagnostic spvDiagnosticCreate(SPVPosition position, ByteBuffer message) { return null; }
    @Nullable public static SPVDiagnostic spvDiagnosticCreate(SPVPosition position, CharSequence message) { return null; }
    public static void spvDiagnosticDestroy(@Nullable SPVDiagnostic diagnostic) {}
    public static int spvDiagnosticPrint(@Nullable SPVDiagnostic diagnostic) { return SPV_SUCCESS; }
}
