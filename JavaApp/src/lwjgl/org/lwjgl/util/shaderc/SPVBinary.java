package org.lwjgl.util.shaderc;

import java.nio.ByteBuffer;

import javax.annotation.Nullable;

import org.lwjgl.system.MemoryStack;
import org.lwjgl.system.NativeResource;
import org.lwjgl.system.Struct;

import static org.lwjgl.system.MemoryUtil.*;

/** Crystall stand-in for the LWJGL 3.4 struct {@code spv_binary_t} (SPIR-V words), written against LWJGL 3.3.3. */
public class SPVBinary extends Struct<SPVBinary> implements NativeResource {

    public static final int SIZEOF;
    public static final int ALIGNOF;
    public static final int CODE;
    public static final int WORDCOUNT;

    static {
        Layout layout = __struct(
            __member(POINTER_SIZE),
            __member(POINTER_SIZE)
        );
        SIZEOF = layout.getSize();
        ALIGNOF = layout.getAlignment();
        CODE = layout.offsetof(0);
        WORDCOUNT = layout.offsetof(1);

    }

    protected SPVBinary(long address, @Nullable ByteBuffer container) { super(address, container); }

    public SPVBinary(ByteBuffer container) { this(memAddress(container), __checkContainer(container, SIZEOF)); }

    @Override protected SPVBinary create(long address, @Nullable ByteBuffer container) { return new SPVBinary(address, container); }

    @Override public int sizeof() { return SIZEOF; }

    public long ncode() { return memGetAddress(address() + CODE); }
    public java.nio.IntBuffer code() { return memIntBuffer(memGetAddress(address() + CODE), (int) wordCount()); }
    public long wordCount() { return memGetAddress(address() + WORDCOUNT); }
    public static long nwordCount(long struct) { return memGetAddress(struct + WORDCOUNT); }

    public static SPVBinary malloc() { return new SPVBinary(nmemAllocChecked(SIZEOF), null); }
    public static SPVBinary calloc() { return new SPVBinary(nmemCallocChecked(1, SIZEOF), null); }
    public static SPVBinary create() { ByteBuffer container = BufferUtils_create(SIZEOF); return new SPVBinary(memAddress(container), container); }
    public static SPVBinary create(long address) { return new SPVBinary(address, null); }
    @Nullable public static SPVBinary createSafe(long address) { return address == NULL ? null : new SPVBinary(address, null); }
    public static SPVBinary malloc(MemoryStack stack) { return new SPVBinary(stack.nmalloc(ALIGNOF, SIZEOF), null); }
    public static SPVBinary calloc(MemoryStack stack) { return new SPVBinary(stack.ncalloc(ALIGNOF, 1, SIZEOF), null); }

    private static ByteBuffer BufferUtils_create(int size) { return org.lwjgl.BufferUtils.createByteBuffer(size); }
}
