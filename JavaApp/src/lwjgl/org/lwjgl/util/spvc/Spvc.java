package org.lwjgl.util.spvc;

import java.io.File;
import java.nio.IntBuffer;

import org.lwjgl.PointerBuffer;
import org.lwjgl.system.Library;
import org.lwjgl.system.MemoryStack;
import org.lwjgl.system.SharedLibrary;

import static org.lwjgl.system.APIUtil.*;
import static org.lwjgl.system.JNI.*;
import static org.lwjgl.system.MemoryStack.*;
import static org.lwjgl.system.MemoryUtil.*;

/**
 * SPIRV-Cross C API, written by Crystall against LWJGL 3.3.3 (Minecraft 26.3 needs lwjgl-spvc 3.4).
 * It calls into libspirv-cross-c-shared, which the app already ships for MobileGlues.
 * Only the functions Minecraft uses are bound.
 */
public final class Spvc {
    private Spvc() {}

    private static final SharedLibrary SPVC = load();

    private static SharedLibrary load() {
        String name = System.getProperty("org.lwjgl.spvc.libname", "libspirv-cross-c-shared.0.dylib");
        String bundle = System.getenv("BUNDLE_PATH");
        if (bundle != null) {
            File bundled = new File(bundle, "Frameworks/" + name);
            if (bundled.exists()) {
                return Library.loadNative(Spvc.class, "org.lwjgl.spvc", bundled.getAbsolutePath());
            }
        }
        return Library.loadNative(Spvc.class, "org.lwjgl.spvc", name);
    }

    public static SharedLibrary getLibrary() {
        return SPVC;
    }

    // Minecraft 26.4 builds shaders on several worker threads at once, and the same SPIRV-Cross
    // library also serves MobileGlues. With parallel calls 26.4 ended in std::bad_alloc inside
    // SPIRV-Cross on shaders that had just worked: let one SPIRV-Cross call run at a time.
    private static final Object LOCK = new Object();

    // ---- trace: the first shader steps go to the log, to find where a native crash happens ----

    private static int traced;

    public static void trace(String step) {
        if (traced >= 200) return;
        traced++;
        System.err.println("[Crystall shader trace " + traced + "] " + step);
        System.err.flush();
    }

    public static final class Functions {
        private Functions() {}

        public static final long
            context_create = apiGetFunctionAddress(SPVC, "spvc_context_create"),
            context_destroy = apiGetFunctionAddress(SPVC, "spvc_context_destroy"),
            context_parse_spirv = apiGetFunctionAddress(SPVC, "spvc_context_parse_spirv"),
            context_create_compiler = apiGetFunctionAddress(SPVC, "spvc_context_create_compiler"),
            compiler_create_compiler_options = apiGetFunctionAddress(SPVC, "spvc_compiler_create_compiler_options"),
            compiler_options_set_bool = apiGetFunctionAddress(SPVC, "spvc_compiler_options_set_bool"),
            compiler_options_set_uint = apiGetFunctionAddress(SPVC, "spvc_compiler_options_set_uint"),
            compiler_install_compiler_options = apiGetFunctionAddress(SPVC, "spvc_compiler_install_compiler_options"),
            compiler_compile = apiGetFunctionAddress(SPVC, "spvc_compiler_compile"),
            compiler_create_shader_resources = apiGetFunctionAddress(SPVC, "spvc_compiler_create_shader_resources"),
            resources_get_resource_list_for_type = apiGetFunctionAddress(SPVC, "spvc_resources_get_resource_list_for_type"),
            compiler_get_decoration = apiGetFunctionAddress(SPVC, "spvc_compiler_get_decoration"),
            compiler_get_name = apiGetFunctionAddress(SPVC, "spvc_compiler_get_name"),
            compiler_set_name = apiGetFunctionAddress(SPVC, "spvc_compiler_set_name"),
            compiler_set_entry_point = apiGetFunctionAddress(SPVC, "spvc_compiler_set_entry_point"),
            compiler_get_type_handle = apiGetFunctionAddress(SPVC, "spvc_compiler_get_type_handle"),
            compiler_get_declared_struct_size = apiGetFunctionAddress(SPVC, "spvc_compiler_get_declared_struct_size"),
            compiler_get_binary_offset_for_decoration = apiGetFunctionAddress(SPVC, "spvc_compiler_get_binary_offset_for_decoration"),
            type_get_basetype = apiGetFunctionAddress(SPVC, "spvc_type_get_basetype"),
            type_get_vector_size = apiGetFunctionAddress(SPVC, "spvc_type_get_vector_size"),
            type_get_num_array_dimensions = apiGetFunctionAddress(SPVC, "spvc_type_get_num_array_dimensions"),
            type_get_array_dimension = apiGetFunctionAddress(SPVC, "spvc_type_get_array_dimension"),
            type_get_image_dimension = apiGetFunctionAddress(SPVC, "spvc_type_get_image_dimension");
    }

    // ---- context ----

    public static int spvc_context_create(PointerBuffer context) {
        synchronized (LOCK) { return invokePI(memAddress(context), Functions.context_create); }
    }

    public static void spvc_context_destroy(long context) {
        synchronized (LOCK) { invokePV(context, Functions.context_destroy); }
    }

    public static int spvc_context_parse_spirv(long context, IntBuffer spirv, long word_count, PointerBuffer parsed_ir) {
        trace("SPIRV-Cross parse: " + word_count + " words (buffer holds " + spirv.remaining() + ")");
        int result;
        synchronized (LOCK) { result = invokePPPPI(context, memAddress(spirv), word_count, memAddress(parsed_ir), Functions.context_parse_spirv); }
        trace("SPIRV-Cross parse done: " + result);
        return result;
    }

    public static int spvc_context_create_compiler(long context, int backend, long parsed_ir, int mode, PointerBuffer compiler) {
        trace("SPIRV-Cross compiler: backend " + backend + ", mode " + mode);
        synchronized (LOCK) { return invokePPPI(context, backend, parsed_ir, mode, memAddress(compiler), Functions.context_create_compiler); }
    }

    // ---- compiler options ----

    public static int spvc_compiler_create_compiler_options(long compiler, PointerBuffer options) {
        synchronized (LOCK) { return invokePPI(compiler, memAddress(options), Functions.compiler_create_compiler_options); }
    }

    public static int spvc_compiler_options_set_bool(long options, int option, boolean value) {
        synchronized (LOCK) { return invokePI(options, option, value ? 1 : 0, Functions.compiler_options_set_bool); }
    }

    public static int spvc_compiler_options_set_uint(long options, int option, int value) {
        synchronized (LOCK) { return invokePI(options, option, value, Functions.compiler_options_set_uint); }
    }

    public static int spvc_compiler_install_compiler_options(long compiler, long options) {
        synchronized (LOCK) { return invokePPI(compiler, options, Functions.compiler_install_compiler_options); }
    }

    public static int spvc_compiler_compile(long compiler, PointerBuffer source) {
        trace("SPIRV-Cross compile");
        int result;
        synchronized (LOCK) { result = invokePPI(compiler, memAddress(source), Functions.compiler_compile); }
        String glsl = result == 0 ? memUTF8Safe(source.get(source.position())) : null;
        trace("SPIRV-Cross compile done: " + result + (glsl == null ? "" : ", " + glsl.length() + " chars, starts "
            + glsl.substring(0, Math.min(60, glsl.length())).replace('\n', ' ')));
        return result;
    }

    // ---- reflection ----

    public static int spvc_compiler_create_shader_resources(long compiler, PointerBuffer resources) {
        trace("SPIRV-Cross reflect resources");
        synchronized (LOCK) { return invokePPI(compiler, memAddress(resources), Functions.compiler_create_shader_resources); }
    }

    public static int spvc_resources_get_resource_list_for_type(long resources, int type, PointerBuffer resource_list, PointerBuffer resource_size) {
        synchronized (LOCK) { return invokePPPI(resources, type, memAddress(resource_list), memAddress(resource_size), Functions.resources_get_resource_list_for_type); }
    }

    public static int spvc_compiler_get_decoration(long compiler, int id, int decoration) {
        synchronized (LOCK) { return invokePI(compiler, id, decoration, Functions.compiler_get_decoration); }
    }

    public static String spvc_compiler_get_name(long compiler, int id) {
        synchronized (LOCK) { return memUTF8Safe(invokePP(compiler, id, Functions.compiler_get_name)); }
    }

    public static void spvc_compiler_set_name(long compiler, int id, CharSequence argument) {
        MemoryStack stack = stackGet();
        int stackPointer = stack.getPointer();
        try {
            stack.nUTF8(argument, true);
            long argumentEncoded = stack.getPointerAddress();
            synchronized (LOCK) { invokePPV(compiler, id, argumentEncoded, Functions.compiler_set_name); }
        } finally {
            stack.setPointer(stackPointer);
        }
    }

    public static int spvc_compiler_set_entry_point(long compiler, CharSequence name, int model) {
        MemoryStack stack = stackGet();
        int stackPointer = stack.getPointer();
        try {
            stack.nUTF8(name, true);
            long nameEncoded = stack.getPointerAddress();
            synchronized (LOCK) { return invokePPI(compiler, nameEncoded, model, Functions.compiler_set_entry_point); }
        } finally {
            stack.setPointer(stackPointer);
        }
    }

    public static long spvc_compiler_get_type_handle(long compiler, int id) {
        synchronized (LOCK) { return invokePP(compiler, id, Functions.compiler_get_type_handle); }
    }

    public static int spvc_compiler_get_declared_struct_size(long compiler, long struct_type, PointerBuffer size) {
        trace("SPIRV-Cross struct size");
        synchronized (LOCK) { return invokePPPI(compiler, struct_type, memAddress(size), Functions.compiler_get_declared_struct_size); }
    }

    public static boolean spvc_compiler_get_binary_offset_for_decoration(long compiler, int id, int decoration, IntBuffer word_offset) {
        synchronized (LOCK) { return invokePPZ(compiler, id, decoration, memAddress(word_offset), Functions.compiler_get_binary_offset_for_decoration); }
    }

    // ---- types ----

    public static int spvc_type_get_basetype(long type) {
        synchronized (LOCK) { return invokePI(type, Functions.type_get_basetype); }
    }

    public static int spvc_type_get_vector_size(long type) {
        synchronized (LOCK) { return invokePI(type, Functions.type_get_vector_size); }
    }

    public static int spvc_type_get_num_array_dimensions(long type) {
        synchronized (LOCK) { return invokePI(type, Functions.type_get_num_array_dimensions); }
    }

    public static int spvc_type_get_array_dimension(long type, int dimension) {
        synchronized (LOCK) { return invokePI(type, dimension, Functions.type_get_array_dimension); }
    }

    public static int spvc_type_get_image_dimension(long type) {
        synchronized (LOCK) { return invokePI(type, Functions.type_get_image_dimension); }
    }
}
