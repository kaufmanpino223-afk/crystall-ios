package org.lwjgl.util.shaderc;

import java.nio.ByteBuffer;

import javax.annotation.Nullable;

import org.lwjgl.system.MemoryStack;
import org.lwjgl.system.NativeResource;
import org.lwjgl.system.Struct;

import static org.lwjgl.system.MemoryUtil.*;

/** Crystall stand-in for the LWJGL 3.4 struct {@code spv_text_t} (SPIR-V assembly text), written against LWJGL 3.3.3. */
public class SPVText extends Struct<SPVText> implements NativeResource {

    public static final int SIZEOF;
    public static final int ALIGNOF;
    public static final int STR;
    public static final int LENGTH;

    static {
        Layout layout = __struct(
            __member(POINTER_SIZE),
            __member(POINTER_SIZE)
        );
        SIZEOF = layout.getSize();
        ALIGNOF = layout.getAlignment();
        STR = layout.offsetof(0);
        LENGTH = layout.offsetof(1);

    }

    protected SPVText(long address, @Nullable ByteBuffer container) { super(address, container); }

    public SPVText(ByteBuffer container) { this(memAddress(container), __checkContainer(container, SIZEOF)); }

    @Override protected SPVText create(long address, @Nullable ByteBuffer container) { return new SPVText(address, container); }

    @Override public int sizeof() { return SIZEOF; }

    @Nullable public String strString() { return memUTF8Safe(memGetAddress(address() + STR)); }
    public long length() { return memGetAddress(address() + LENGTH); }
    @Nullable public static String nstrString(long struct) { return memUTF8Safe(memGetAddress(struct + STR)); }
    public static long nlength(long struct) { return memGetAddress(struct + LENGTH); }

    public static SPVText malloc() { return new SPVText(nmemAllocChecked(SIZEOF), null); }
    public static SPVText calloc() { return new SPVText(nmemCallocChecked(1, SIZEOF), null); }
    public static SPVText create() { ByteBuffer container = BufferUtils_create(SIZEOF); return new SPVText(memAddress(container), container); }
    public static SPVText create(long address) { return new SPVText(address, null); }
    @Nullable public static SPVText createSafe(long address) { return address == NULL ? null : new SPVText(address, null); }
    public static SPVText malloc(MemoryStack stack) { return new SPVText(stack.nmalloc(ALIGNOF, SIZEOF), null); }
    public static SPVText calloc(MemoryStack stack) { return new SPVText(stack.ncalloc(ALIGNOF, 1, SIZEOF), null); }

    private static ByteBuffer BufferUtils_create(int size) { return org.lwjgl.BufferUtils.createByteBuffer(size); }
}
